"""Static integrity and security checks for the ABS-EFK Kubernetes repository."""

from __future__ import annotations

import ipaddress
import re
import shutil
import subprocess
from pathlib import Path

import pytest
import yaml

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO_ROOT / "scripts"
EFK_DIR = REPO_ROOT / "efk_deploy"


def _load_kustomize_docs(overlay: str) -> list[dict]:
    if shutil.which("kubectl") is None:
        pytest.skip("kubectl not installed")
    overlay_path = EFK_DIR / "overlays" / overlay
    proc = subprocess.run(
        ["kubectl", "kustomize", str(overlay_path)],
        capture_output=True,
        text=True,
        check=True,
    )
    return [doc for doc in yaml.safe_load_all(proc.stdout) if doc]


def test_settings_yaml_valid() -> None:
    settings = yaml.safe_load((REPO_ROOT / "settings.yaml").read_text(encoding="utf-8"))

    control_ip = ipaddress.IPv4Address(settings["network"]["control_ip"])
    pod_cidr = ipaddress.IPv4Network(settings["network"]["pod_cidr"], strict=True)
    service_cidr = ipaddress.IPv4Network(settings["network"]["service_cidr"], strict=True)
    assert not pod_cidr.overlaps(service_cidr)

    workers = int(settings["nodes"]["workers"]["count"])
    assert workers >= 1
    last_octet = int(str(control_ip).split(".")[-1])
    assert last_octet + workers <= 254

    assert settings["cluster_name"] == "ABS-EFK"
    for key in ("box", "kubernetes", "calico", "local_path_provisioner", "metrics_server"):
        assert settings["software"][key], f"Missing software.{key}"


def test_no_committed_secrets_or_runtime_artifacts() -> None:
    forbidden_paths = [
        REPO_ROOT / "configs" / "config",
        REPO_ROOT / "configs" / "join.sh",
        REPO_ROOT / "configs" / "token",
        EFK_DIR / "overlays" / "prod" / "secrets.env",
    ]
    for path in forbidden_paths:
        assert not path.exists(), f"Runtime secret file must not exist in repo: {path}"

    secret_patterns = [
        re.compile(r"BEGIN (?:RSA |EC )?PRIVATE KEY"),
        re.compile(r"kubeadm join .*--token\s+[a-z0-9]{6}\.[a-z0-9]{16}"),
        re.compile("eyJhbGci" + "OiJSUzI1NiIs"),
    ]
    for file_path in REPO_ROOT.rglob("*"):
        if not file_path.is_file():
            continue
        if any(part in {".vagrant", ".git", ".venv", "__pycache__"} for part in file_path.parts):
            continue
        text = file_path.read_text(encoding="utf-8", errors="ignore")
        for pattern in secret_patterns:
            assert not pattern.search(text), f"Potential secret found in {file_path}"


def test_shell_scripts_strict_and_clean() -> None:
    scripts = sorted(SCRIPTS_DIR.glob("*.sh"))
    assert scripts, "Expected provisioning scripts in scripts/"
    for script in scripts:
        content = script.read_text(encoding="utf-8")
        assert content.startswith("#!/usr/bin/env bash"), f"{script.name} must use #!/usr/bin/env bash"
        assert "set -eu" in content, f"{script.name} must enable strict mode"
        assert "prerelease:/main" not in content, f"{script.name} must not use prerelease CRI-O repo"
        assert '>> "${CONFIG_PATH}/token"' not in content
        if shutil.which("bash"):
            subprocess.run(["bash", "-n", str(script)], check=True)


@pytest.mark.parametrize("overlay", ["dev", "prod"])
def test_kustomize_workloads_hardened(overlay: str) -> None:
    docs = _load_kustomize_docs(overlay)
    workloads = [d for d in docs if d.get("kind") in {"Deployment", "StatefulSet", "DaemonSet"}]
    assert len(workloads) == 3

    for workload in workloads:
        name = workload["metadata"]["name"]
        pod_spec = workload["spec"]["template"]["spec"]
        for container in pod_spec["containers"]:
            image = container["image"]
            assert ":" in image and not image.endswith(":latest"), f"{name} must pin image tag: {image}"
            resources = container.get("resources", {})
            assert resources.get("requests"), f"{name} missing resources.requests"
            assert resources.get("limits"), f"{name} missing resources.limits"
            assert container.get("readinessProbe"), f"{name} missing readinessProbe"
            assert container.get("livenessProbe"), f"{name} missing livenessProbe"

            sec = container.get("securityContext", {})
            assert sec.get("allowPrivilegeEscalation") is False, f"{name} must disable privilege escalation"
            assert not sec.get("privileged", False), f"{name} must not run privileged"
            dropped = sec.get("capabilities", {}).get("drop", [])
            assert "ALL" in dropped, f"{name} must drop ALL capabilities"


@pytest.mark.parametrize("overlay", ["dev", "prod"])
def test_fluent_bit_and_services_consistency(overlay: str) -> None:
    docs = _load_kustomize_docs(overlay)
    by_kind_name = {(d["kind"], d["metadata"]["name"]): d for d in docs}

    assert ("Service", "elasticsearch") in by_kind_name
    assert ("Service", "elasticsearch-headless") in by_kind_name
    assert ("Service", "kibana") in by_kind_name
    assert ("Job", "elasticsearch-ilm-setup") in by_kind_name

    for netpol_name in ("elasticsearch-netpol", "kibana-netpol", "fluent-bit-netpol"):
        assert ("NetworkPolicy", netpol_name) in by_kind_name

    fb_cm = by_kind_name[("ConfigMap", "fluent-bit-config")]["data"]
    fb_conf = fb_cm["fluent-bit.conf"]
    assert "Parser            cri" in fb_conf
    assert "Parser            docker" not in fb_conf
    assert "Exclude_Path      /var/log/containers/*_logging_fluent-bit-*.log" in fb_conf
    assert "elasticsearch.logging.svc.cluster.local" in fb_conf
    assert "[PARSER]\n    Name        cri" in fb_cm["parsers.conf"] or "Name        cri" in fb_cm["parsers.conf"]

    fb_ds = by_kind_name[("DaemonSet", "fluent-bit")]
    fb_pod = fb_ds["spec"]["template"]["spec"]
    assert any(t.get("operator") == "Exists" for t in fb_pod.get("tolerations", []))
    volumes = {v["name"]: v for v in fb_pod["volumes"]}
    assert "dockerlog" not in volumes
    assert "hostPath" in volumes["fluentbit-db"]
    assert volumes["fluentbit-db"]["hostPath"]["type"] == "DirectoryOrCreate"
    mounts = {m["name"]: m for m in fb_pod["containers"][0]["volumeMounts"]}
    assert mounts["varlog"].get("readOnly") is True


def test_prod_overlay_ha_and_security() -> None:
    docs = _load_kustomize_docs("prod")
    by_kind_name = {(d["kind"], d["metadata"]["name"]): d for d in docs}

    assert ("PodDisruptionBudget", "elasticsearch-pdb") in by_kind_name

    es_sts = by_kind_name[("StatefulSet", "elasticsearch")]
    assert es_sts["spec"]["replicas"] == 3
    es_env = {e["name"]: e for e in es_sts["spec"]["template"]["spec"]["containers"][0]["env"]}
    assert "discovery.type" not in es_env
    assert es_env["xpack.security.enabled"]["value"] == "true"
    assert es_env["ELASTIC_PASSWORD"]["valueFrom"]["secretKeyRef"]["name"] == "efk-credentials"

    kibana_dep = by_kind_name[("Deployment", "kibana")]
    assert kibana_dep["spec"]["replicas"] == 2
    kibana_env = {e["name"]: e for e in kibana_dep["spec"]["template"]["spec"]["containers"][0]["env"]}
    assert kibana_env["ELASTICSEARCH_USERNAME"]["value"] == "kibana_system"

    fb_conf = by_kind_name[("ConfigMap", "fluent-bit-config")]["data"]["fluent-bit.conf"]
    assert "HTTP_User          ${ELASTICSEARCH_USERNAME}" in fb_conf
    assert "HTTP_Passwd        ${ELASTICSEARCH_PASSWORD}" in fb_conf
