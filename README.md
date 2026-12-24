# secure-supply-chain-pipeline

[![build-scan-sign](https://github.com/vigneshwaraprabu/secure-supply-chain-pipeline/actions/workflows/build-scan-sign.yml/badge.svg?branch=main)](https://github.com/vigneshwaraprabu/secure-supply-chain-pipeline/actions/workflows/build-scan-sign.yml)

> **Status: work in progress.** Built phase by phase; see [Roadmap](#roadmap).

## The problem

Anyone who can push an image to a registry can make a cluster run it. Tags are mutable, base images carry known CVEs, and nothing proves that the image running in production came from your CI and not from a laptop or a compromised account.

## The outcome

A reproducible, end-to-end secure software supply chain for a small sample app, from source to a running pod, where the cluster **only runs images that were built and signed by this repository's GitHub Actions workflow**:

- an **unsigned** image is **rejected** by the admission controller
- an image **signed by this workflow** is **allowed** and runs

Everything runs on free tooling (public GitHub repo, GHCR, a local kind cluster).

## Pipeline flow

```mermaid
flowchart LR
    A[git push] --> B[GitHub Actions]
    B --> C[Hadolint<br/>Dockerfile lint]
    C --> D[buildx build + push<br/>ghcr.io]
    D --> E[Trivy<br/>fail on CRITICAL]
    E --> F[Syft<br/>SBOM]
    F --> G[Cosign keyless<br/>sign by digest<br/>+ attest SBOM]
    G --> H[kind + Kyverno<br/>ImageValidatingPolicy]
    H --> I{Signed by<br/>this workflow?}
    I -- no --> J[Admission denied]
    I -- yes --> K[Pod runs]
```

The full trust chain and the results of each check are in [`docs/architecture.md`](docs/architecture.md).

Signing is keyless: the workflow's GitHub OIDC token is exchanged for a short-lived Fulcio certificate, and the signature is recorded in the Rekor transparency log. Images are signed by digest, never by tag.

## Planned stack

| Concern | Tool |
|---|---|
| CI | GitHub Actions |
| Registry | GHCR |
| Dockerfile lint | Hadolint |
| Vulnerability scan | Trivy |
| SBOM | Syft (SPDX / CycloneDX) |
| Signing and attestation | Cosign / Sigstore (keyless) |
| Local cluster | kind |
| Admission policy | Kyverno `ImageValidatingPolicy` |

Tool versions and maintenance status will be listed here once each tool is wired in.

## Roadmap

- [x] Phase 1: sample app, multi-stage non-root Dockerfile, Hadolint, build and push to GHCR
- [x] Phase 2: Trivy scan, Syft SBOM
- [x] Phase 3: Cosign keyless signing, SBOM attestation, kind + Kyverno, `ImageValidatingPolicy`
- [ ] Phase 4: blocked vs allowed demo (done), architecture docs and results (done), lessons learned

## Local build

Prerequisites: Docker, [Hadolint](https://github.com/hadolint/hadolint) (v2.15.1 used) and Go (only to run the app tests).

```bash
# 1. Lint the Dockerfile (same config as CI)
hadolint --config .hadolint.yaml Dockerfile

# 2. Run the unit tests
(cd app && go test ./...)

# 3. Build and run the image
docker build --build-arg VERSION=local -t ssc-app:local .
docker run --rm -p 8080:8080 ssc-app:local

# 4. In another terminal
curl localhost:8080/version   # {"version":"local"}
curl localhost:8080/healthz   # ok
```

The image is built in two stages and the final stage is `scratch`, running as the non-root user `65532`.

## Published image

On every push to `main`, CI builds a multi-arch image (`linux/amd64`, `linux/arm64`) and pushes it to GHCR. Pull requests are built but not pushed.

```bash
docker pull ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline:latest
```

Tags: `latest`, `main` and `sha-<full commit SHA>`. Tags are mutable, so later stages sign and verify the image by **digest**, which is printed in each run's job summary.

## Vulnerability scanning

After the image is pushed, CI scans it **by digest** with [Trivy](https://github.com/aquasecurity/trivy) (v0.76.2):

1. A full report (all severities) is uploaded as SARIF to the repository's **Security → Code scanning** tab.
2. A gate step fails the pipeline if any vulnerability at the configured severity has a fix available.

| Setting | Default | How to change |
|---|---|---|
| Failing severity | `CRITICAL` | Repository variable `TRIVY_FAIL_SEVERITY`, e.g. `HIGH,CRITICAL` |
| Unfixed vulnerabilities | ignored by the gate | `ignore-unfixed` in the workflow |

Because the scan runs after the push, a failing image still exists in GHCR, but signing only runs after a passing scan, so the cluster policy will refuse it.

Run the same scan locally:

```bash
trivy image --severity CRITICAL --ignore-unfixed \
  ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline:latest
```

## SBOM

After a passing scan, CI generates a Software Bill of Materials for the pushed image (by digest) with [Syft](https://github.com/anchore/syft) (v1.57.2) in **SPDX 2.3 JSON** format.

- Download it from the workflow run's **Artifacts** section (`sbom.spdx.json`, kept 30 days).
- In Phase 3 the same SBOM is attached to the image as a signed Cosign attestation, so it travels with the image in GHCR.

Generate it locally:

```bash
syft ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline:latest -o spdx-json=sbom.spdx.json
```

For this image the SBOM is small: a static Go binary on `scratch` contains only the app module and the Go standard library.

## Image signing

After the scan and SBOM jobs pass, CI signs the image **by digest** with [Cosign](https://github.com/sigstore/cosign) (v3.1.6) using keyless signing. There is no private key to store or leak:

1. GitHub issues the job a short-lived OIDC token.
2. Sigstore's Fulcio exchanges it for a short-lived certificate bound to this workflow's identity.
3. The signature is recorded in the public Rekor transparency log and stored next to the image in GHCR.

Verify it yourself (requires Cosign):

```bash
cosign verify \
  --certificate-identity https://github.com/vigneshwaraprabu/secure-supply-chain-pipeline/.github/workflows/build-scan-sign.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline@sha256:<digest>
```

Take the digest from the workflow run's job summary. Verification checks **who signed** (this workflow on `main`), not just that a signature exists.

### SBOM attestation

The SPDX SBOM is also attached to the image as a signed [in-toto](https://in-toto.io) attestation (`cosign attest --type spdxjson`), signed by the same workflow identity. Anyone can fetch and verify it:

```bash
cosign verify-attestation --type spdxjson \
  --certificate-identity https://github.com/vigneshwaraprabu/secure-supply-chain-pipeline/.github/workflows/build-scan-sign.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline@sha256:<digest> \
  | jq -r '.payload | @base64d | fromjson | .predicate.packages[].name'
```

The last line decodes the attestation payload and lists the packages in the SBOM.

## Local cluster

Prerequisites: Docker, [kind](https://kind.sigs.k8s.io) (v0.33.0), `kubectl` and [Helm](https://helm.sh).

```bash
make up       # kind cluster (Kubernetes v1.36.4) + Kyverno v1.20.0 via Helm
make status   # Kyverno pods should all be Running
make down     # delete the cluster
```

The cluster name defaults to `ssc-demo`; override it with `make up CLUSTER=<name>`.

## Admission policy

`make policy` creates a `demo` namespace and applies a Kyverno [`ImageValidatingPolicy`](k8s/kyverno/image-validating-policy.yaml). In namespaces labelled `supply-chain/enforce-signed-images=true`, a pod is admitted only if every image has a Cosign keyless signature whose certificate identity is this repository's `build-scan-sign.yml` workflow on `main`, issued by GitHub's OIDC provider. The policy denies everything else. It also rewrites tags to digests, so what runs is what was verified.

```bash
make up && make policy

# Unsigned image: denied
kubectl -n demo run unsigned --image=nginx:1.27 --restart=Never
# ... denied the request: ... failed to verify cosign signatures: no signatures found

# Image built and signed by this workflow: admitted
kubectl -n demo run signed --restart=Never \
  --image=ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline:latest
```

Notes:

- The first check against a registry can exceed the 10 s admission webhook timeout and fail with `context deadline exceeded`. The pod is still rejected (the policy fails closed); retry to see the policy message.
- Namespaces without the label are not enforced. This keeps system components such as `kube-system` unaffected.

## Demo: blocked vs allowed

```bash
make up       # kind cluster + Kyverno
make policy   # namespace + ImageValidatingPolicy
make demo     # unsigned image blocked, then signed image allowed
make down
```

| Step | Script | Image | Outcome |
|---|---|---|---|
| 1 | [`scripts/demo-blocked.sh`](scripts/demo-blocked.sh) | `docker.io/library/nginx:1.27` (unsigned) | Rejected at admission: `no signatures found` |
| 2 | [`scripts/demo-allowed.sh`](scripts/demo-allowed.sh) | `ghcr.io/vigneshwaraprabu/secure-supply-chain-pipeline:latest` (signed by this workflow) | Runs; `/version` returns the commit SHA it was built from |

Both scripts deploy the same hardened [`k8s/deployment.yaml`](k8s/deployment.yaml) (non-root, read-only root filesystem, all capabilities dropped) and only swap the image. Override the images with `UNSIGNED_IMAGE` and `SIGNED_IMAGE`. The recorded run is in [`docs/demo-output.txt`](docs/demo-output.txt).

The scripts pin `--context kind-ssc-demo`, so they never touch whatever cluster your current kubectl context points at.

## Scope

This is a **demo / portfolio project**, not a production-ready platform. Production concerns such as multi-cluster policy rollout, key and identity governance, exception handling and monitoring are out of scope. This will be stated per component as it is built.
