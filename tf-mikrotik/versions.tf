terraform {
  required_version = ">= 1.9.0, < 2.0.0"
  required_providers {
    routeros = {
      source  = "terraform-routeros/routeros"
      version = "~> 1.99"
    }
  }
}

provider "routeros" {
  hosturl        = var.router_hosturl
  username       = var.router_username
  password       = var.router_password
  ca_certificate = var.router_ca_certificate
  insecure       = false
}
