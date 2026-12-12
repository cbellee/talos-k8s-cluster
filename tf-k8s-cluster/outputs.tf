output "control_plane_ips" {
  description = "Three control-plane nodes, also hosting workloads."
  value       = { for name, node in var.control_planes : name => node.ip }
}

output "api_endpoint" {
  description = "HA Kubernetes API endpoint; do not use the VIP for talosctl."
  value       = local.api_endpoint
}

output "kubeconfig_path" {
  description = "Dedicated credentials; ~/.kube/config is never modified."
  value       = abspath(local_sensitive_file.kubeconfig.filename)
}

output "talosconfig_path" {
  description = "Dedicated Talos credentials using direct node IPs."
  value       = abspath(local_sensitive_file.talosconfig.filename)
}

output "installer_image" {
  description = "Matching signed QEMU-agent installer image to preserve Secure Boot and extensions during Talos upgrades."
  value       = data.talos_image_factory_urls.qemu.urls.installer_secureboot
}
