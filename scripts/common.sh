#!/usr/bin/env bash
# Common setup for all Kubernetes nodes (control plane and workers).

set -euxo pipefail

# Configure systemd-resolved DNS servers
sudo mkdir -p /etc/systemd/resolved.conf.d
cat <<EOF | sudo tee /etc/systemd/resolved.conf.d/dns_servers.conf >/dev/null
[Resolve]
DNS=${DNS_SERVERS}
EOF
sudo systemctl restart systemd-resolved

# Disable swap immediately and across reboots (idempotent)
sudo swapoff -a
sudo sed -i '/[[:space:]]swap[[:space:]]/ s/^\([^#]\)/#\1/' /etc/fstab
(crontab -l 2>/dev/null | grep -Fv "@reboot /sbin/swapoff -a" || true; echo "@reboot /sbin/swapoff -a") | crontab -

# Kernel modules required by Kubernetes networking
cat <<EOF | sudo tee /etc/modules-load.d/k8s.conf >/dev/null
overlay
br_netfilter
EOF
sudo modprobe overlay
sudo modprobe br_netfilter

# Sysctl parameters required for Kubernetes networking and Elasticsearch mmap/FDs
cat <<EOF | sudo tee /etc/sysctl.d/k8s.conf >/dev/null
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
vm.max_map_count                    = 262144
fs.inotify.max_user_watches         = 524288
fs.inotify.max_user_instances       = 512
fs.file-max                         = 131072
EOF
sudo sysctl --system

# Base APT prerequisites
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -y
sudo apt-get install -y \
  apt-transport-https \
  ca-certificates \
  curl \
  gpg \
  jq \
  nfs-common \
  software-properties-common

sudo mkdir -p -m 0755 /etc/apt/keyrings

# Install CRI-O from the stable Kubernetes versioned channel
curl -fsSL "https://pkgs.k8s.io/addons:/cri-o:/stable:/v${KUBERNETES_VERSION_SHORT}/deb/Release.key" \
  | sudo gpg --dearmor --yes -o /etc/apt/keyrings/cri-o-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/cri-o-apt-keyring.gpg] https://pkgs.k8s.io/addons:/cri-o:/stable:/v${KUBERNETES_VERSION_SHORT}/deb/ /" \
  | sudo tee /etc/apt/sources.list.d/cri-o.list >/dev/null

# Add Kubernetes APT repository
curl -fsSL "https://pkgs.k8s.io/core:/stable:/v${KUBERNETES_VERSION_SHORT}/deb/Release.key" \
  | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v${KUBERNETES_VERSION_SHORT}/deb/ /" \
  | sudo tee /etc/apt/sources.list.d/kubernetes.list >/dev/null

sudo apt-get update -y
sudo apt-get install -y \
  cri-o \
  "kubelet=${KUBERNETES_VERSION}" \
  "kubectl=${KUBERNETES_VERSION}" \
  "kubeadm=${KUBERNETES_VERSION}"

sudo apt-mark hold kubelet kubectl kubeadm cri-o

sudo systemctl daemon-reload
sudo systemctl enable --now cri-o

# Determine node private IP deterministically (prefer NODE_IP passed by Vagrantfile)
local_ip="${NODE_IP:-}"
if [ -z "${local_ip}" ]; then
  local_ip="$(ip --json addr show | jq -r '.[] | select(.ifname != "lo" and .ifname != "eth0") | .addr_info[] | select(.family == "inet") | .local' | head -n 1)"
fi

{
  echo "KUBELET_EXTRA_ARGS=--node-ip=${local_ip}"
  if [ -n "${ENVIRONMENT:-}" ]; then
    printf "%s\n" "${ENVIRONMENT}"
  fi
} | sudo tee /etc/default/kubelet >/dev/null

sudo systemctl restart kubelet || true
