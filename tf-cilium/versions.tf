terraform {
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "= 3.3.0"
    }
  }
}

provider "helm" {
  kubernetes = {
    config_path    = abspath("${path.module}/../tf-k8s-cluster/artifacts/kubeconfig")
    config_context = "admin@${var.cluster_name}"
  }
}
