#!/usr/bin/env bash
# Deploy the ABS-EFK stack (dev or prod overlay) and verify component readiness.

set -euo pipefail

OVERLAY="${1:-dev}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OVERLAY_DIR="${REPO_ROOT}/efk_deploy/overlays/${OVERLAY}"

if [ ! -d "${OVERLAY_DIR}" ]; then
  echo "Usage: $0 [dev|prod]" >&2
  echo "Unknown overlay: ${OVERLAY}" >&2
  exit 1
fi

if [ "${OVERLAY}" = "prod" ]; then
  if ! kubectl -n logging get secret efk-credentials >/dev/null 2>&1; then
    echo "ERROR: Production overlay requires secret 'efk-credentials' in namespace 'logging'." >&2
    echo "Create it first, e.g.:" >&2
    echo "  kubectl create namespace logging --dry-run=client -o yaml | kubectl apply -f -" >&2
    echo "  kubectl -n logging create secret generic efk-credentials --from-env-file=efk_deploy/overlays/prod/secrets.env" >&2
    exit 1
  fi
  if ! kubectl -n logging get secret efk-tls >/dev/null 2>&1; then
    echo "ERROR: Production overlay requires secret 'efk-tls' (elastic-certificates.p12) in namespace 'logging'." >&2
    echo "Generate it with elasticsearch-certutil and create the secret:" >&2
    echo "  kubectl -n logging create secret generic efk-tls --from-file=elastic-certificates.p12=./elastic-certificates.p12" >&2
    exit 1
  fi
fi

echo "[+] Applying ABS-EFK Kustomize overlay: ${OVERLAY}"
kubectl apply -k "${OVERLAY_DIR}"

echo "[+] Waiting for Elasticsearch StatefulSet..."
kubectl -n logging rollout status statefulset/elasticsearch --timeout=300s

echo "[+] Waiting for ILM policy setup Job..."
kubectl -n logging wait --for=condition=complete job/elasticsearch-ilm-setup --timeout=180s

echo "[+] Waiting for Kibana Deployment..."
kubectl -n logging rollout status deployment/kibana --timeout=300s

echo "[+] Waiting for Fluent Bit DaemonSet..."
kubectl -n logging rollout status daemonset/fluent-bit --timeout=180s

echo "[+] ABS-EFK stack (${OVERLAY}) is ready:"
kubectl -n logging get pods,svc,pvc
