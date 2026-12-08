#!/usr/bin/env bash
# Control plane initialization, Calico CNI, local-path StorageClass, and metrics-server.

set -euxo pipefail

NODENAME="$(hostname -s)"
CONFIG_PATH="/vagrant/configs"

if [ ! -f /etc/kubernetes/admin.conf ]; then
  sudo kubeadm config images pull
  sudo kubeadm init \
    --apiserver-advertise-address="${CONTROL_IP}" \
    --apiserver-cert-extra-sans="${CONTROL_IP}" \
    --pod-network-cidr="${POD_CIDR}" \
    --service-cidr="${SERVICE_CIDR}" \
    --node-name="${NODENAME}"
fi

mkdir -p "${HOME}/.kube"
sudo cp -f /etc/kubernetes/admin.conf "${HOME}/.kube/config"
sudo chown "$(id -u):$(id -g)" "${HOME}/.kube/config"

sudo mkdir -p /var/lib/calico
sudo chmod 0755 /var/lib/calico

# Export kubeconfig and join command for workers and host CLI
mkdir -p "${CONFIG_PATH}"
sudo cp -f /etc/kubernetes/admin.conf "${CONFIG_PATH}/config"
sudo chmod 0600 "${CONFIG_PATH}/config"

kubeadm token create --print-join-command > "${CONFIG_PATH}/join.sh"
chmod 0700 "${CONFIG_PATH}/join.sh"

# Configure vagrant user kubeconfig
sudo -i -u vagrant bash -c "mkdir -p /home/vagrant/.kube && cp -f '${CONFIG_PATH}/config' /home/vagrant/.kube/config && chmod 0600 /home/vagrant/.kube/config"

# Install Calico CNI pinned to CALICO_VERSION and aligned with POD_CIDR
curl -fsSL "https://raw.githubusercontent.com/projectcalico/calico/v${CALICO_VERSION}/manifests/calico.yaml" -o /tmp/calico.yaml
sed -i "s|# - name: CALICO_IPV4POOL_CIDR|- name: CALICO_IPV4POOL_CIDR|g" /tmp/calico.yaml
sed -i "s|#   value: \"192.168.0.0/16\"|  value: \"${POD_CIDR}\"|g" /tmp/calico.yaml
kubectl apply -f /tmp/calico.yaml

# Install Rancher local-path-provisioner as default StorageClass so StatefulSet PVCs bind
kubectl apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/v${LOCAL_PATH_PROVISIONER_VERSION}/deploy/local-path-storage.yaml"
kubectl patch storageclass local-path -p '{"metadata": {"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

# Install pinned Kubernetes metrics-server and allow kubeadm self-signed kubelet certs
curl -fsSL "https://github.com/kubernetes-sigs/metrics-server/releases/download/v${METRICS_SERVER_VERSION}/components.yaml" -o /tmp/metrics-server.yaml
kubectl apply -f /tmp/metrics-server.yaml
kubectl -n kube-system patch deployment metrics-server --type='json' \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' \
  || true
