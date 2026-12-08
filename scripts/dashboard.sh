#!/usr/bin/env bash
# Deploys the Kubernetes Dashboard when DASHBOARD_VERSION is configured.

set -euxo pipefail

CONFIG_PATH="/vagrant/configs"

if [ -z "${DASHBOARD_VERSION:-}" ]; then
  echo "DASHBOARD_VERSION is empty; skipping Kubernetes Dashboard installation."
  exit 0
fi

sudo -i -u vagrant kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s

sudo -i -u vagrant kubectl create namespace kubernetes-dashboard --dry-run=client -o yaml \
  | sudo -i -u vagrant kubectl apply -f -

cat <<EOF | sudo -i -u vagrant kubectl apply -f -
apiVersion: v1
kind: ServiceAccount
metadata:
  name: admin-user
  namespace: kubernetes-dashboard
EOF

cat <<EOF | sudo -i -u vagrant kubectl apply -f -
apiVersion: v1
kind: Secret
type: kubernetes.io/service-account-token
metadata:
  name: admin-user
  namespace: kubernetes-dashboard
  annotations:
    kubernetes.io/service-account.name: admin-user
EOF

cat <<EOF | sudo -i -u vagrant kubectl apply -f -
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: admin-user
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: admin-user
    namespace: kubernetes-dashboard
EOF

sudo -i -u vagrant kubectl apply -f "https://raw.githubusercontent.com/kubernetes/dashboard/v${DASHBOARD_VERSION}/aio/deploy/recommended.yaml"

# Wait for the service-account token controller to populate the Secret
token=""
for _ in $(seq 1 30); do
  token="$(sudo -i -u vagrant kubectl -n kubernetes-dashboard get secret/admin-user -o go-template='{{if .data.token}}{{.data.token | base64decode}}{{end}}' || true)"
  if [ -n "${token}" ]; then
    break
  fi
  sleep 2
done

if [ -z "${token}" ]; then
  echo "ERROR: Timed out waiting for admin-user token." >&2
  exit 1
fi

printf "%s\n" "${token}" > "${CONFIG_PATH}/token"
chmod 0600 "${CONFIG_PATH}/token"
echo "Dashboard token saved to ${CONFIG_PATH}/token"
