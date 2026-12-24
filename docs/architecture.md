# Architecture

How an image gets from a `git push` to a running pod, and what is checked at each step.

## Trust chain

The cluster never trusts a registry, a tag or a person. It trusts one thing: a signature whose certificate says "this exact workflow, on `main`, in this repository, issued by GitHub's OIDC provider".

```mermaid
sequenceDiagram
    autonumber
    participant Dev as Developer
    participant GH as GitHub Actions
    participant Reg as GHCR
    participant Sig as Sigstore<br/>(Fulcio + Rekor)
    participant K8s as Kubernetes API
    participant Kyv as Kyverno<br/>(admission webhook)

    Dev->>GH: git push to main
    GH->>GH: Hadolint, build
    GH->>Reg: push image (get digest)
    GH->>GH: Trivy scan by digest, Syft SBOM
    GH->>Sig: OIDC token, request short-lived certificate
    Sig-->>GH: certificate bound to workflow identity
    GH->>Reg: signature and SBOM attestation, by digest
    GH->>Sig: record in Rekor transparency log

    Dev->>K8s: create pod or Deployment in labelled namespace
    K8s->>Kyv: admission review
    Kyv->>Reg: fetch signature for the image
    Kyv->>Kyv: certificate identity and issuer match the policy?
    alt signed by this workflow
        Kyv-->>K8s: allow, rewrite tag to digest
    else unsigned or wrong identity
        Kyv-->>K8s: deny
    end
```

## Stages and what each one guarantees

| Stage | Tool | Guarantees | Does not guarantee |
|---|---|---|---|
| Lint | Hadolint | Dockerfile follows common best practice | Anything about the built image |
| Build | buildx | Reproducible multi-arch build, non-root `scratch` image | Bit-for-bit reproducibility |
| Scan | Trivy | No fixable CRITICAL vulnerability (configurable) in the pushed digest | Absence of unknown or unfixed vulnerabilities |
| SBOM | Syft | Machine-readable inventory of the image contents | That the inventory is complete for every ecosystem |
| Sign | Cosign (keyless) | The digest was signed by this workflow, publicly logged | That the code in the commit is safe |
| Attest | Cosign | The SBOM is bound to the digest and signed by the same identity | Provenance of the build steps (not implemented) |
| Admit | Kyverno `ImageValidatingPolicy` | Only digests signed by this workflow run in enforced namespaces | Protection in unlabelled namespaces |

## Design decisions

- **Sign by digest, never by tag.** Tags are mutable; a digest names exact content. The policy also rewrites tags to digests at admission, so what runs is what was verified.
- **Keyless signing.** No private key exists to leak or rotate. Trust comes from the workflow identity, and the Rekor log makes signing events publicly auditable.
- **Verify identity, not just presence.** A signature from any other workflow, branch or repository is rejected. This was tested by pointing the policy at a wrong identity.
- **Fail closed.** If the registry or signature lookup cannot be completed, the pod is rejected rather than admitted.
- **Opt-in enforcement per namespace.** A namespace label turns enforcement on, so system namespaces such as `kube-system` are never blocked by accident.
- **Scan after push, sign after scan.** The scan needs a digest, so a failing image can exist in the registry, but it never gets a signature and the cluster refuses it.
- **Pinned everything.** Actions are pinned to commit SHAs, tool versions are explicit, and each job requests only the permissions it needs.

## Results

All results come from real runs of this repository.

| Check | Result |
|---|---|
| Hadolint on the Dockerfile | Pass |
| Image build | `linux/amd64` and `linux/arm64`, pushed to GHCR |
| Trivy (CRITICAL, fixable) | 0 findings, gate passes |
| SBOM (SPDX 2.3) | 3 packages: the app module and the Go standard library |
| Cosign signature verification in CI | Verified against the workflow identity |
| SBOM attestation verification in CI | Verified against the workflow identity |
| Unsigned image (`nginx:1.27`) in an enforced namespace | Denied: `no signatures found` |
| Image signed by this workflow in an enforced namespace | Admitted; tag rewritten to digest; `/version` returns the build commit |
| Policy pointed at a different workflow identity | Denied: certificate identity mismatch |
| Unsigned image in an unlabelled namespace | Admitted (intended; enforcement is opt-in) |

The recorded demo run is in [`demo-output.txt`](demo-output.txt).

## Known limits

- This is a demo, not a production platform; see the Scope section of the README.
- No build provenance (SLSA) attestation is produced yet.
- The first lookup against a registry can exceed the 10 s webhook timeout. The pod is still rejected, and a retry returns the policy message.
- The policy trusts one workflow identity. A real organisation would also need identity governance and an exception process.
