variable "router_hosturl" {
  description = "RouterOS HTTPS REST endpoint reachable from the Terraform runner."
  type        = string
}

variable "router_username" {
  type = string
}

variable "router_password" {
  type      = string
  sensitive = true
}

variable "router_ca_certificate" {
  description = "Path to the trusted RouterOS CA certificate, or empty for system trust."
  type        = string
  default     = ""
}

variable "bgp_instance_name" {
  description = "Existing shared instance managed separately; never recreated here."
  type        = string
  default     = "bgp-1"
}

variable "bgp_template_name" {
  description = "Existing shared template managed separately."
  type        = string
  default     = "k8s-cluster-template"
}

variable "router_as" {
  type    = string
  default = "64512"
}

variable "router_address" {
  type    = string
  default = "192.168.89.1"
}

variable "enable_peers" {
  description = "Enable peer sessions after verifying that advertised networks do not overlap other systems."
  type        = bool
  default     = false
}

variable "loadbalancer_cidr" {
  type    = string
  default = "172.16.0.0/16"
  validation {
    condition     = can(cidrnetmask(var.loadbalancer_cidr))
    error_message = "Provide an IPv4 LoadBalancer pool CIDR."
  }
}

variable "talos_nodes" {
  description = "Node IPs and actual Kubernetes-assigned pod CIDRs; verify before applying."
  type = map(object({
    address  = string
    pod_cidr = string
  }))
  default = {
    talos-cp-01 = { address = "192.168.89.30", pod_cidr = "10.244.1.0/24" }
    talos-cp-02 = { address = "192.168.89.31", pod_cidr = "10.244.2.0/24" }
    talos-cp-03 = { address = "192.168.89.32", pod_cidr = "10.244.0.0/24" }
  }
  validation {
    condition = (
      length(var.talos_nodes) == 3 &&
      length(distinct([for node in var.talos_nodes : node.address])) == 3 &&
      length(distinct([for node in var.talos_nodes : node.pod_cidr])) == 3 &&
      alltrue([for node in var.talos_nodes :
        can(cidrnetmask("${node.address}/32")) && can(cidrnetmask(node.pod_cidr))
      ])
    )
    error_message = "Provide exactly three distinct IPv4 node addresses and IPv4 pod CIDRs."
  }
}

variable "cluster_name" {
  type    = string
  default = "talos-k8s-cluster"
}

variable "discover_pod_cidrs" {
  description = "Read actual node PodCIDRs from Kubernetes instead of using the configured fallback assignments."
  type        = bool
  default     = true
}
