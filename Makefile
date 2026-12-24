CLUSTER        ?= ssc-demo
# Helm chart 3.10.0 installs Kyverno v1.20.0.
KYVERNO_CHART  ?= 3.10.0
KYVERNO_NS     ?= kyverno

.DEFAULT_GOAL := help
.PHONY: help up policy demo down status

help: ## Show available targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-8s %s\n", $$1, $$2}'

up: ## Create the kind cluster and install Kyverno
	@command -v kind >/dev/null || { echo "kind is required"; exit 1; }
	@command -v kubectl >/dev/null || { echo "kubectl is required"; exit 1; }
	@command -v helm >/dev/null || { echo "helm is required"; exit 1; }
	@kind get clusters | grep -qx '$(CLUSTER)' \
		|| kind create cluster --name $(CLUSTER) --config kind/kind-config.yaml
	helm repo add kyverno https://kyverno.github.io/kyverno --force-update
	helm upgrade --install kyverno kyverno/kyverno \
		--kube-context kind-$(CLUSTER) \
		--namespace $(KYVERNO_NS) --create-namespace \
		--version $(KYVERNO_CHART) --wait --timeout 5m

policy: ## Apply the demo namespace and the signed-image policy
	kubectl --context kind-$(CLUSTER) apply -f k8s/namespace.yaml
	kubectl --context kind-$(CLUSTER) apply -f k8s/kyverno/image-validating-policy.yaml
	kubectl --context kind-$(CLUSTER) wait \
		--for=jsonpath='{.status.conditionStatus.ready}'=true \
		imagevalidatingpolicy/require-signed-images --timeout=60s

demo: ## Run the blocked (unsigned) then allowed (signed) demo
	CLUSTER=$(CLUSTER) ./scripts/demo-blocked.sh
	@echo
	CLUSTER=$(CLUSTER) ./scripts/demo-allowed.sh

status: ## Show Kyverno pods
	kubectl --context kind-$(CLUSTER) -n $(KYVERNO_NS) get pods

down: ## Delete the kind cluster
	kind delete cluster --name $(CLUSTER)
