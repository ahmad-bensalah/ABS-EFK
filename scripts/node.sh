#!/usr/bin/env bash
# Worker node join and labeling (idempotent).

set -euxo pipefail

CONFIG_PATH="/vagrant/configs"
NODENAME="$(hostname -s)"

if [ ! -f /etc/kubernetes/kubelet.conf ]; then
  sudo bash "${CONFIG_PATH}/join.sh"
fi

sudo -i -u vagrant bash -c "
  set -euo pipefail
  mkdir -p /home/vagrant/.kube
  cp -f '${CONFIG_PATH}/config' /home/vagrant/.kube/config
  chmod 0600 /home/vagrant/.kube/config
  kubectl label node '${NODENAME}' node-role.kubernetes.io/worker=worker --overwrite
"
