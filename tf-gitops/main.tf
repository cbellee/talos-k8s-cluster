variable "cluster_name" {
  type    = string
  default = "talos-k8s-cluster"

  validation {
    condition     = var.cluster_name == "talos-k8s-cluster"
    error_message = "The checked-in GitOps entrypoint targets talos-k8s-cluster."
  }
}

variable "github_owner" {
  type    = string
  default = "cbellee"
}

variable "github_repository" {
  description = "Existing initialized GitHub repository containing the committed GitOps manifests."
  type        = string
  default     = "talos-k8s-cluster"
}

variable "sops_age_key_path" {
  description = "Local age key matching .sops.yaml; never commit this private key."
  type        = string
  default     = "~/.config/sops/age/keys.txt"
}

resource "kubernetes_namespace_v1" "flux_system" {
  metadata {
    name = "flux-system"
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "kubernetes_secret_v1" "sops_age" {
  metadata {
    name      = "sops-age"
    namespace = kubernetes_namespace_v1.flux_system.metadata[0].name
  }
  data = {
    "age.agekey" = sensitive(file(pathexpand(var.sops_age_key_path)))
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "tls_private_key" "flux" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"

  lifecycle {
    prevent_destroy = true
  }
}

resource "github_repository_deploy_key" "flux" {
  title      = "${var.cluster_name}-terraform-flux"
  repository = var.github_repository
  key        = tls_private_key.flux.public_key_openssh
  read_only  = false

  lifecycle {
    prevent_destroy = true
  }
}

resource "flux_bootstrap_git" "cluster" {
  depends_on = [
    kubernetes_secret_v1.sops_age,
    github_repository_deploy_key.flux,
  ]

  path                 = "gitops/clusters/${var.cluster_name}"
  version              = "v2.9.1"
  embedded_manifests   = false
  keep_namespace       = true
  delete_git_manifests = false

  lifecycle {
    prevent_destroy = true
  }
}
