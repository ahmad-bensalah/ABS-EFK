require "yaml"

vagrant_root = File.dirname(File.expand_path(__FILE__))
settings = YAML.safe_load_file(File.join(vagrant_root, "settings.yaml"))

ip_match = settings.dig("network", "control_ip").to_s.match(/^((?:\d{1,3}\.){3})(\d{1,3})$/)
raise "Invalid network.control_ip in settings.yaml" unless ip_match

IP_NW = ip_match.captures[0]
IP_START = Integer(ip_match.captures[1])
NUM_WORKER_NODES = Integer(settings.dig("nodes", "workers", "count"))
raise "Worker IP range exceeds 254" if IP_START + NUM_WORKER_NODES > 254

K8S_VERSION = settings.dig("software", "kubernetes").to_s
K8S_VERSION_SHORT = K8S_VERSION.split(".")[0..1].join(".")

# Build idempotent /etc/hosts entries once for all VMs
host_entries = ["#{IP_NW}#{IP_START} controlplane"]
(1..NUM_WORKER_NODES).each do |i|
  host_entries << "#{IP_NW}#{IP_START + i} node0#{i}"
end
HOSTS_BLOCK = host_entries.join("\n")

Vagrant.configure("2") do |config|
  arch = `uname -m`.strip
  if %w[aarch64 arm64].include?(arch)
    config.vm.box = settings.dig("software", "box_arm64") || settings.dig("software", "box")
  else
    config.vm.box = settings.dig("software", "box")
  end
  config.vm.box_check_update = true

  config.vm.provision "shell",
    env: { "HOSTS_BLOCK" => HOSTS_BLOCK },
    inline: <<-SHELL
      set -euo pipefail
      sed -i '/# BEGIN ABS-EFK CLUSTER HOSTS/,/# END ABS-EFK CLUSTER HOSTS/d' /etc/hosts
      {
        echo "# BEGIN ABS-EFK CLUSTER HOSTS"
        printf "%s\n" "$HOSTS_BLOCK"
        echo "# END ABS-EFK CLUSTER HOSTS"
      } >> /etc/hosts
    SHELL

  # ----------------------
  # CONTROL PLANE VM
  # ----------------------
  config.vm.define "controlplane" do |controlplane|
    control_ip = settings.dig("network", "control_ip")
    controlplane.vm.hostname = "controlplane"
    controlplane.vm.network "private_network", ip: control_ip

    if settings["shared_folders"]
      settings["shared_folders"].each do |shared_folder|
        controlplane.vm.synced_folder shared_folder["host_path"], shared_folder["vm_path"]
      end
    end

    controlplane.vm.provider "virtualbox" do |vb|
      vb.cpus = settings.dig("nodes", "control", "cpu")
      vb.memory = settings.dig("nodes", "control", "memory")
      cluster_name = settings["cluster_name"].to_s
      vb.customize ["modifyvm", :id, "--groups", "/#{cluster_name}"] unless cluster_name.empty?
    end

    controlplane.vm.provision "shell",
      env: {
        "DNS_SERVERS" => settings.dig("network", "dns_servers").join(" "),
        "ENVIRONMENT" => settings["environment"].to_s,
        "KUBERNETES_VERSION" => K8S_VERSION,
        "KUBERNETES_VERSION_SHORT" => K8S_VERSION_SHORT,
        "NODE_IP" => control_ip,
        "OS" => settings.dig("software", "os").to_s
      },
      path: "scripts/common.sh"

    controlplane.vm.provision "shell",
      env: {
        "CALICO_VERSION" => settings.dig("software", "calico").to_s,
        "CONTROL_IP" => control_ip,
        "LOCAL_PATH_PROVISIONER_VERSION" => settings.dig("software", "local_path_provisioner").to_s,
        "METRICS_SERVER_VERSION" => settings.dig("software", "metrics_server").to_s,
        "POD_CIDR" => settings.dig("network", "pod_cidr").to_s,
        "SERVICE_CIDR" => settings.dig("network", "service_cidr").to_s
      },
      path: "scripts/master.sh"
  end

  # ----------------------
  # WORKER NODES
  # ----------------------
  (1..NUM_WORKER_NODES).each do |i|
    config.vm.define "node0#{i}" do |node|
      worker_ip = "#{IP_NW}#{IP_START + i}"
      node.vm.hostname = "node0#{i}"
      node.vm.network "private_network", ip: worker_ip

      if settings["shared_folders"]
        settings["shared_folders"].each do |shared_folder|
          node.vm.synced_folder shared_folder["host_path"], shared_folder["vm_path"]
        end
      end

      node.vm.provider "virtualbox" do |vb|
        vb.cpus = settings.dig("nodes", "workers", "cpu")
        vb.memory = settings.dig("nodes", "workers", "memory")
        cluster_name = settings["cluster_name"].to_s
        vb.customize ["modifyvm", :id, "--groups", "/#{cluster_name}"] unless cluster_name.empty?
      end

      node.vm.provision "shell",
        env: {
          "DNS_SERVERS" => settings.dig("network", "dns_servers").join(" "),
          "ENVIRONMENT" => settings["environment"].to_s,
          "KUBERNETES_VERSION" => K8S_VERSION,
          "KUBERNETES_VERSION_SHORT" => K8S_VERSION_SHORT,
          "NODE_IP" => worker_ip,
          "OS" => settings.dig("software", "os").to_s
        },
        path: "scripts/common.sh"

      node.vm.provision "shell", path: "scripts/node.sh"

      dashboard_version = settings.dig("software", "dashboard").to_s
      if i == NUM_WORKER_NODES && !dashboard_version.empty?
        node.vm.provision "shell",
          env: { "DASHBOARD_VERSION" => dashboard_version },
          path: "scripts/dashboard.sh"
      end
    end
  end
end
