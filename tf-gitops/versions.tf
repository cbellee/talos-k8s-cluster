terraform {
  required_version = ">= 1.9.0, < 2.0.0"

  required_providers {
    flux = {
      source  = "fluxcd/flux"
      version = "= 1.10.2"
    }
    github = {
      source  = "integrations/github"
      version = "= 6.13.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "= 3.6.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "= 4.4.2"
    }
  }
}

provider "kubernetes" {
  config_path    = abspath("${path.module}/../tf-k8s-cluster/artifacts/kubeconfig")
  config_context = "admin@${var.cluster_name}"
}

provider "github" {
  owner = var.github_owner
}

provider "flux" {
  kubernetes = {
    config_path    = abspath("${path.module}/../tf-k8s-cluster/artifacts/kubeconfig")
    config_context = "admin@${var.cluster_name}"
  }
  git = {
    url                     = "ssh://git@github.com/${var.github_owner}/${var.github_repository}"
    branch                  = "main"
    commit_message_appendix = "\n\nCo-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
    ssh = {
      username    = "git"
      private_key = tls_private_key.flux.private_key_pem
    }
  }
}
