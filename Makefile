CLUSTER      ?= n26-pg-lab
CNPG_VERSION ?= 1.25.1
NS           ?= databases

.PHONY: help test lab up monitoring operator database drill-failover drill-pitr down

help:
	@echo "make test            unit tests + catalog policy check"
	@echo "make lab             kind cluster + monitoring + CloudNativePG + HA database"
	@echo "make drill-failover  Drill 1: kill the primary under write load"
	@echo "make drill-pitr      Drill 2: DROP TABLE, then point-in-time restore"
	@echo "make down            delete the kind cluster"

test:
	python -m pytest -q
	python scripts/validate_catalog.py catalog/databases.yaml

lab: up monitoring operator database

up:
	kind create cluster --name $(CLUSTER) --config kind/kind-config.yaml

monitoring:
	helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
	helm repo update
	helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
	  --namespace monitoring --create-namespace \
	  -f monitoring/kube-prometheus-values.yaml --wait --timeout 10m

operator:
	kubectl apply --server-side -f \
	  https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-1.25/releases/cnpg-$(CNPG_VERSION).yaml
	kubectl -n cnpg-system rollout status deployment/cnpg-controller-manager --timeout=180s

database:
	kubectl apply -f k8s/namespaces.yaml
	for ns in minio $(NS); do \
	  kubectl -n $$ns create secret generic minio-creds \
	    --from-literal=ACCESS_KEY_ID=lab-admin \
	    --from-literal=ACCESS_SECRET_KEY=lab-only-change-me \
	    --dry-run=client -o yaml | kubectl apply -f - ; \
	done
	kubectl apply -f k8s/minio.yaml
	kubectl -n minio wait --for=condition=complete job/create-bucket --timeout=300s
	kubectl apply -f k8s/cluster.yaml -f k8s/scheduled-backup.yaml
	kubectl apply -f monitoring/prometheus-rules.yaml
	kubectl -n $(NS) wait --for=condition=Ready cluster/payments-db --timeout=600s
	kubectl -n $(NS) get cluster payments-db

drill-failover:
	./drills/failover.sh

drill-pitr:
	./drills/pitr.sh

down:
	kind delete cluster --name $(CLUSTER)
