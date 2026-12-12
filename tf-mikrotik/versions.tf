terraform {
  required_version = ">= 1.9.0, < 2.0.0"
  required_providers {
    routeros = {
      source  = "shinbunbun/routeros"
      version = "= 2.2.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "= 3.6.0"
    }
  }
}

provider "kubernetes" {
  config_path    = abspath("${path.module}/../tf-k8s-cluster/artifacts/kubeconfig")
  config_context = "admin@${var.cluster_name}"
}

provider "routeros" {
  hosturl        = var.router_hosturl
  username       = var.router_username
  password       = var.router_password
  ca_certificate = var.router_ca_certificate
  insecure       = false
}
