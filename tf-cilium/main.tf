variable "cluster_name" {
  description = "Must match the Talos cluster name; used to select the explicit kubeconfig context."
  type        = string
  default     = "talos-k8s-cluster"
}

variable "cilium_version" {
  description = "Pinned Cilium Helm chart version, compatible with Kubernetes 1.36."
  type        = string
  default     = "1.20.5"

  validation {
    condition     = can(regex("^1\\.20\\.[0-9]+$", var.cilium_version))
    error_message = "Use a stable Cilium 1.20.x release for this cluster."
  }
}

variable "enable_gateway_api" {
  description = "Enable Gateway API only after the Gateway API CRDs have been installed."
  type        = bool
  default     = false
}

resource "helm_release" "cilium" {
  name       = "cilium"
  repository = "https://helm.cilium.io/"
  chart      = "cilium"
  version    = var.cilium_version
  namespace  = "kube-system"
  values = [
    file("${path.module}/cilium-values.yaml"),
    yamlencode({ gatewayAPI = { enabled = var.enable_gateway_api } }),
  ]
  wait    = true
  timeout = 900
}

output "cilium_version" {
  value = helm_release.cilium.version
}
