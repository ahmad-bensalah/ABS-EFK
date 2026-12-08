<h1 align="center">ABS-EFK</h1>

<p align="center">
  Reproducible Vagrant + kubeadm Kubernetes cluster running a hardened<br>
  Elasticsearch, Fluent Bit, and Kibana (EFK) centralized logging stack.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Kubernetes-1.31-326CE5?logo=kubernetes&logoColor=white" alt="Kubernetes 1.31">
  <img src="https://img.shields.io/badge/Elasticsearch-8.12.2-005571?logo=elasticsearch&logoColor=white" alt="Elasticsearch 8.12.2">
  <img src="https://img.shields.io/badge/Fluent%20Bit-3.0.4-49BDA5" alt="Fluent Bit 3.0.4">
  <img src="https://img.shields.io/badge/Kibana-8.12.2-005571?logo=kibana&logoColor=white" alt="Kibana 8.12.2">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT license"></a>
</p>

<p align="center">
  <a href="#architecture">Architecture</a>
  ·
  <a href="#key-design-decisions">Design &amp; Security</a>
  ·
  <a href="#local-setup">Local setup</a>
  ·
  <a href="#production-overlay">Production overlay</a>
  ·
  <a href="#verification">Verification</a>
</p>

<br>

This repository provisions a multi-node Kubernetes 1.31 cluster (CRI-O + Calico +
local-path StorageClass + metrics-server) with Vagrant and VirtualBox, then deploys
**ABS-EFK**, a Kustomize-managed EFK stack in the `logging` namespace with Index
Lifecycle Management (ILM), zero-trust `NetworkPolicy` isolation, and separate
`dev` and `prod` overlays.

## Architecture

```mermaid
flowchart LR
    pods["Cluster Pods<br/>(CRI-O /var/log/containers/*.log)"] --> fb["Fluent Bit DaemonSet<br/>CRI parser + K8s filter<br/>persistent tail DB"]
    api["Kubernetes API<br/>(pod & namespace metadata)"] -.-> fb
    fb -->|"HTTP :9200<br/>fluentbit_writer"| es[("Elasticsearch StatefulSet<br/>8.12.2 + PVC")]
    ilm["ILM Setup Job<br/>rollover + 7d retention"] --> es
    es -->|"ClusterIP :9200<br/>kibana_system"| kb["Kibana Deployment<br/>8.12.2"]
    kb --> svc["Kibana Service :5601<br/>(NodePort 30601 in dev)"]

    classDef node fill:#e0e7ff,stroke:#4f46e5,color:#1b1b1b
    classDef store fill:#fde68a,stroke:#d97706,color:#1b1b1b
    classDef ui fill:#99f6e4,stroke:#0d9488,color:#1b1b1b
    class pods,fb node
    class es,ilm store
    class kb,svc ui
```

### Components

| Component | Kind | Role |
|---|---|---|
| `fluent-bit` | `DaemonSet` | Tails CRI-O logs on all nodes (including control plane), enriches metadata via Kubernetes API, persists file offsets on host, excludes its own logs to avoid feedback loops |
| `elasticsearch` | `StatefulSet` | Stores indexed logs on persistent volumes (`local-path` in dev, 3-node quorum in prod) with startup/readiness/liveness probes |
| `elasticsearch-ilm-setup` | `Job` | Configures `k8s-logs-policy` (1 GB / 1 day rollover, 7 day deletion) and `k8s-logs-template`, plus `kibana_system` and `fluentbit_writer` credentials in prod |
| `kibana` | `Deployment` + `Service` | Serves the Kibana UI on port `5601` (`NodePort 30601` in `dev`, `ClusterIP` with 2 replicas in `prod`) |

## Key design decisions

- **CRI-O log parsing, not Docker JSON**: Nodes run CRI-O, so Fluent Bit uses the `cri` regex parser (`%Y-%m-%dT%H:%M:%S.%L%z`) with `Merge_Log On` and a `json` sub-parser for structured application logs, and mounts `/var/log` read-only without any bogus `/var/lib/docker/containers` path.
- **No privileged initContainers**: Host kernel settings (`vm.max_map_count=262144`, `fs.file-max=131072`) are applied at provisioning time in [`scripts/common.sh`](scripts/common.sh), and Elasticsearch runs non-root (`UID/GID 1000`, `fsGroup: 1000`, `drop: ["ALL"]`).
- **Default StorageClass out of the box**: [`scripts/master.sh`](scripts/master.sh) installs Rancher `local-path-provisioner` as the default `StorageClass` so the Elasticsearch `StatefulSet` PVC binds automatically.
- **Zero-trust `NetworkPolicy` isolation**: [`network-policy.yaml`](efk_deploy/base/network-policy.yaml) restricts Elasticsearch port `9200` strictly to `kibana`, `fluent-bit`, `elasticsearch-ilm`, and intra-cluster peers, and port `9300` to `elasticsearch` pods only.
- **Least-privilege credentials in `prod`**: Kibana 8.x blocks running as the `elastic` superuser; the setup job configures `kibana_system` and creates a write-scoped `fluentbit_writer` role restricted to `logstash-*`.
- **No committed credentials**: `configs/config`, `configs/join.sh`, `configs/token`, and `secrets.env` are gitignored and generated locally at runtime.

## Local setup

### Prerequisites

- VirtualBox and Vagrant (`2.4+`)
- At least **12 GB host RAM** (default cluster allocates 3 GB × 3 VMs = 9 GB RAM + 4 vCPUs)
- `kubectl` on the host machine
- On Linux/macOS VirtualBox, allow the private subnet in `/etc/vbox/networks.conf`:

```bash
sudo mkdir -p /etc/vbox
echo "* 0.0.0.0/0 ::/0" | sudo tee -a /etc/vbox/networks.conf
```

### Boot cluster & deploy ABS-EFK (`dev` overlay)

```bash
git clone https://github.com/ahmad-bensalah/ABS-EFK.git
cd ABS-EFK
vagrant up
export KUBECONFIG="$(pwd)/configs/config"
make status
make deploy-dev
```

Verify log ingestion with the sample structured JSON logger:

```bash
make logs
```

| Endpoint | URL / Command |
|---|---|
| Kibana (`dev` NodePort) | `http://10.0.0.11:30601` (or `kubectl -n logging port-forward svc/kibana 5601:5601`) |
| Kubernetes Dashboard | `kubectl proxy` then open `http://localhost:8001/api/v1/namespaces/kubernetes-dashboard/services/https:kubernetes-dashboard:/proxy/` using token in `configs/token` |

In Kibana, create a Data View matching `logstash-*` with timestamp field `@timestamp`.

## Production overlay

The [`prod` overlay](efk_deploy/overlays/prod/kustomization.yaml) switches the stack to:
- **3-node Elasticsearch cluster** with `podAntiAffinity`, `PodDisruptionBudget` (`minAvailable: 2`), `2 GiB` JVM heap (`4 GiB` container limit), `20 Gi` PVCs, `xpack.security.enabled=true`, and transport TLS
- **2-replica Kibana** authenticating as `kibana_system`
- **Fluent Bit** authenticating as least-privilege `fluentbit_writer`

Create the required secrets before applying (never commit them):

```bash
cp efk_deploy/overlays/prod/secrets.env.example efk_deploy/overlays/prod/secrets.env
# Edit secrets.env with strong passwords

kubectl create namespace logging --dry-run=client -o yaml | kubectl apply -f -
kubectl -n logging create secret generic efk-credentials \
  --from-env-file=efk_deploy/overlays/prod/secrets.env

# Provide Elasticsearch transport PKCS#12 keystore (elastic-certificates.p12)
kubectl -n logging create secret generic efk-tls \
  --from-file=elastic-certificates.p12=./elastic-certificates.p12

make deploy-prod
```

## Configuration

Cluster sizing and pinned software versions live in [`settings.yaml`](settings.yaml):

| Key | Default | Purpose |
|---|---|---|
| `cluster_name` | `ABS-EFK` | VirtualBox VM folder group |
| `network.control_ip` | `10.0.0.10` | Control-plane IP; workers increment sequentially (`.11`, `.12`, ...) |
| `network.pod_cidr` | `172.16.1.0/16` | Pod CIDR wired into both `kubeadm init` and Calico |
| `network.service_cidr` | `172.17.1.0/18` | Kubernetes Service CIDR |
| `nodes.control` / `nodes.workers` | `2c/3G`, `2×1c/3G` | VM CPU, memory (MB), and worker count |
| `software.kubernetes` | `1.31.0-*` | Pinned kubeadm/kubelet/kubectl and matching CRI-O channel |
| `software.calico` | `3.28.2` | Calico CNI manifest version |
| `software.local_path_provisioner` | `0.0.30` | Default `StorageClass` provisioner |
| `software.metrics_server` | `0.7.2` | Pinned Kubernetes metrics-server |
| `software.dashboard` | `2.7.0` | Set to `""` to skip Kubernetes Dashboard |

Common operational commands are wrapped in [`Makefile`](Makefile): `make up`, `make halt`, `make destroy`, `make deploy-dev`, `make deploy-prod`, `make logs`, `make lint`, and `make test`.

## Verification

CI runs automatically on every push to `main` and pull request via [`.github/workflows/ci.yml`](.github/workflows/ci.yml):

```bash
make lint
make test
```

Checks include `yamllint`, `shellcheck`, `ruby -c Vagrantfile`, strict `kubeconform` schema validation on both `dev` and `prod` Kustomize builds, and `pytest` repository integrity assertions.

## Layout

| Path | Contents |
|---|---|
| [`Vagrantfile`](Vagrantfile) | Multi-node VirtualBox + kubeadm VM definitions |
| [`settings.yaml`](settings.yaml) | Cluster topology, CIDRs, and pinned component versions |
| [`scripts/`](scripts/) | Idempotent node bootstrap (`common.sh`, `master.sh`, `node.sh`, `dashboard.sh`, `deploy-efk.sh`) |
| [`efk_deploy/base/`](efk_deploy/base/) | Core Kubernetes manifests (Namespace, Elasticsearch, ILM Job, Kibana, Fluent Bit, NetworkPolicies) |
| [`efk_deploy/overlays/`](efk_deploy/overlays/) | Environment overlays (`dev` single-node + NodePort, `prod` 3-node HA + TLS + auth) |
| [`efk_deploy/examples/`](efk_deploy/examples/) | Sample structured JSON log generator pod |
| [`tests/`](tests/) | Static integrity, security, and Kustomize consistency tests |
| [`.github/workflows/`](.github/workflows/) | GitHub Actions validation pipeline |

## Limits

- **HTTP TLS & Ingress**: The `prod` overlay enables Elasticsearch transport TLS and user authentication, while HTTP traffic inside the cluster (`9200`, `5601`) remains unencrypted behind `NetworkPolicy` unless fronted by an Ingress controller with TLS termination.
- **Vagrant is dev/lab only**: The Vagrant + VirtualBox + `local-path-provisioner` setup targets local multi-node testing; the `prod` Kustomize overlay assumes an existing multi-node Kubernetes cluster with a distributed `StorageClass` and real secrets/certificates.
- **Log retention defaults**: `k8s-logs-policy` rolls over at `1 GB` or `1 day` and deletes indices after `7 days`; adjust [`elasticsearch-ilm.yaml`](efk_deploy/base/elasticsearch-ilm.yaml) to match compliance requirements.

## License

[MIT](LICENSE)
