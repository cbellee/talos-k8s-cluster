resource "talos_machine_secrets" "cluster" {
  talos_version = var.talos_version

  lifecycle {
    prevent_destroy = true
  }
}

locals {
  common_patches = [
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "UserVolumeConfig"
      name       = "local-path"
      volumeType = "directory"
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "KubeNodeConfig"
      taints = {
        "node-role.kubernetes.io/control-plane" = { "$patch" = "delete" }
      }
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "KubeFlannelCNIConfig"
      "$patch"   = "delete"
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "KubeProxyConfig"
      enabled    = false
    }),
    yamlencode({
      apiVersion     = "v1alpha1"
      kind           = "KubeNetworkConfig"
      podSubnets     = [var.pod_network_cidr]
      serviceSubnets = [var.service_cidr]
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "KubePrismConfig"
      port       = 7445
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "Layer2VIPConfig"
      name       = var.api_vip
      link       = "eth0"
    }),
    yamlencode({
      apiVersion    = "v1alpha1"
      kind          = "ResolverConfig"
      nameservers   = [for ip in var.dns_servers : { address = ip }]
      searchDomains = { disableDefault = true }
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "UnattendedInstallConfig"
      installer  = { image = data.talos_image_factory_urls.qemu.urls.installer_secureboot }
      provisioning = {
        diskSelector = { match = "disk.dev_path == '/dev/vda'" }
        wipe         = false
      }
    }),
  ]
}

data "talos_machine_configuration" "node" {
  for_each           = var.control_planes
  cluster_name       = var.cluster_name
  cluster_endpoint   = local.api_endpoint
  machine_type       = "controlplane"
  machine_secrets    = talos_machine_secrets.cluster.machine_secrets
  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version
  config_patches = concat(local.common_patches, [
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "HostnameConfig"
      auto       = "off"
      hostname   = each.key
    }),
    yamlencode({
      apiVersion = "v1alpha1"
      kind       = "LinkConfig"
      name       = "eth0"
      addresses  = [{ address = "${each.value.ip}/${var.netmask_prefix}" }]
      routes     = [{ gateway = var.gateway_ip }]
    }),
  ])
}

resource "talos_machine_configuration_apply" "node" {
  for_each                    = var.control_planes
  depends_on                  = [libvirt_domain.node]
  node                        = each.value.ip
  endpoint                    = each.value.ip
  client_configuration        = talos_machine_secrets.cluster.client_configuration
  machine_configuration_input = data.talos_machine_configuration.node[each.key].machine_configuration
  apply_mode                  = "no_reboot"
  timeouts = {
    create = "15m"
    update = "10m"
  }
}

resource "talos_machine_bootstrap" "cluster" {
  depends_on           = [talos_machine_configuration_apply.node]
  node                 = local.primary_ip
  endpoint             = local.primary_ip
  client_configuration = talos_machine_secrets.cluster.client_configuration
  timeouts             = { create = "15m" }
}

resource "talos_cluster_kubeconfig" "cluster" {
  depends_on           = [talos_machine_bootstrap.cluster]
  node                 = local.primary_ip
  endpoint             = local.primary_ip
  client_configuration = talos_machine_secrets.cluster.client_configuration
  timeouts             = { create = "10m" }
}

data "talos_client_configuration" "cluster" {
  cluster_name         = var.cluster_name
  client_configuration = talos_machine_secrets.cluster.client_configuration
  endpoints            = local.node_ips
  nodes                = [local.primary_ip]
}

resource "local_sensitive_file" "talosconfig" {
  filename             = "${path.module}/artifacts/talosconfig"
  content              = data.talos_client_configuration.cluster.talos_config
  file_permission      = "0600"
  directory_permission = "0700"
}

resource "local_sensitive_file" "kubeconfig" {
  filename             = "${path.module}/artifacts/kubeconfig"
  content              = talos_cluster_kubeconfig.cluster.kubeconfig_raw
  file_permission      = "0600"
  directory_permission = "0700"
}
