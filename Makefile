.PHONY: help up halt destroy status deploy-dev deploy-prod undeploy logs lint test

KUBECONFIG ?= $(CURDIR)/configs/config
export KUBECONFIG

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

up: ## Boot and provision the Vagrant Kubernetes cluster
	vagrant up

halt: ## Gracefully stop all cluster VMs
	vagrant halt

destroy: ## Destroy all cluster VMs and local generated configs
	vagrant destroy -f
	rm -f configs/config configs/join.sh configs/token

status: ## Show cluster nodes and logging pods
	kubectl get nodes -o wide
	kubectl -n logging get pods,svc,pvc

deploy-dev: ## Deploy the ABS-EFK stack (dev overlay) and wait for readiness
	./scripts/deploy-efk.sh dev

deploy-prod: ## Deploy the ABS-EFK stack (prod HA overlay; requires efk-credentials secret)
	./scripts/deploy-efk.sh prod

undeploy: ## Remove the ABS-EFK stack (dev overlay)
	kubectl delete -k efk_deploy/overlays/dev --ignore-not-found

logs: ## Deploy sample structured-log generator pod
	kubectl apply -f efk_deploy/examples/sample-logger.yaml

lint: ## Run static linters (yamllint, shellcheck, ruby, kubeconform)
	yamllint -c .yamllint.yml .
	shellcheck scripts/*.sh
	ruby -c Vagrantfile
	kubectl kustomize efk_deploy/overlays/dev | kubeconform -strict -summary
	kubectl kustomize efk_deploy/overlays/prod | kubeconform -strict -summary

test: ## Run repository integrity test suite
	pytest -q -rs
