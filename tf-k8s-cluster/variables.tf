variable "libvirt_uri" {
  description = "Libvirt connection URI."
  type        = string
  default     = "qemu:///system"
}

variable "bridge" {
  description = "Existing bridge; Terraform does not modify host networking."
  type        = string
  default     = "br0"
}

variable "storage_pool" {
  description = "Existing libvirt pool for Talos disks and NoCloud seed ISOs."
  type        = string
  default     = "default"
}

variable "cluster_name" {
  description = "Unique name for this new cluster and its base image."
  type        = string
  default     = "talos-k8s-cluster"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]+$", var.cluster_name))
    error_message = "Use a lowercase DNS-style cluster name."
  }
}

variable "talos_version" {
  description = "Pinned Talos image version. Changing it is not a rolling OS upgrade."
  type        = string
  default     = "v1.14.8"

  validation {
    condition     = can(regex("^v1\\.14\\.[0-9]+$", var.talos_version))
    error_message = "This configuration uses the Talos 1.14 multi-document schema; use a stable v1.14.x release."
  }
}

variable "kubernetes_version" {
  description = "Initial Kubernetes version; upgrades require talosctl upgrade-k8s."
  type        = string
  default     = "1.36.6"

  validation {
    condition     = can(regex("^1\\.36\\.[0-9]+$", var.kubernetes_version))
    error_message = "Use a stable Kubernetes 1.36.x release for the pinned Talos/Cilium combination."
  }
}

variable "api_vip" {
  description = "Reserved, unused IPv4 address on the node subnet for the Kubernetes API."
  type        = string
  default     = "192.168.89.253"

  validation {
    condition     = can(cidrnetmask("${var.api_vip}/32"))
    error_message = "api_vip must be an IPv4 address."
  }
}

variable "gateway_ip" {
  description = "IPv4 gateway on the bridged node subnet."
  type        = string
  default     = "192.168.89.1"

  validation {
    condition     = can(cidrnetmask("${var.gateway_ip}/32"))
    error_message = "gateway_ip must be an IPv4 address."
  }
}

variable "dns_servers" {
  description = "IPv4 DNS servers reachable from all nodes."
  type        = list(string)
  default     = ["192.168.89.1"]

  validation {
    condition     = length(var.dns_servers) > 0 && alltrue([for ip in var.dns_servers : can(cidrnetmask("${ip}/32"))])
    error_message = "Provide at least one valid IPv4 DNS server."
  }
}

variable "netmask_prefix" {
  description = "IPv4 prefix length shared by nodes, gateway and API VIP."
  type        = number
  default     = 24

  validation {
    condition     = var.netmask_prefix >= 1 && var.netmask_prefix <= 30 && floor(var.netmask_prefix) == var.netmask_prefix
    error_message = "netmask_prefix must be an integer from 1 to 30."
  }
}

variable "pod_network_cidr" {
  description = "Kubernetes pod CIDR, also used by Cilium Kubernetes IPAM."
  type        = string
  default     = "10.244.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.pod_network_cidr))
    error_message = "pod_network_cidr must be an IPv4 CIDR."
  }
}

variable "service_cidr" {
  description = "Kubernetes service CIDR."
  type        = string
  default     = "10.96.0.0/12"

  validation {
    condition     = can(cidrnetmask(var.service_cidr))
    error_message = "service_cidr must be an IPv4 CIDR."
  }
}

variable "disk_size_bytes" {
  description = "Per-node system/ephemeral disk capacity in bytes."
  type        = number
  default     = 107374182400

  validation {
    condition     = var.disk_size_bytes >= 21474836480 && floor(var.disk_size_bytes) == var.disk_size_bytes
    error_message = "Each node needs an integer disk capacity of at least 20 GiB."
  }
}

variable "control_planes" {
  description = "Exactly three new control-plane VMs, all also schedulable for workloads. Memory is MiB."
  type = map(object({
    ip     = string
    mac    = string
    vcpu   = number
    memory = number
  }))
  default = {
    talos-cp-01 = { ip = "192.168.89.30", mac = "52:54:00:89:30:01", vcpu = 4, memory = 6144 }
    talos-cp-02 = { ip = "192.168.89.31", mac = "52:54:00:89:30:02", vcpu = 4, memory = 6144 }
    talos-cp-03 = { ip = "192.168.89.32", mac = "52:54:00:89:30:03", vcpu = 4, memory = 6144 }
  }

  validation {
    condition     = length(var.control_planes) == 3
    error_message = "Define exactly three control-plane nodes; this cluster has no separate workers."
  }

  validation {
    condition = alltrue([for name, node in var.control_planes :
      can(regex("^talos-[a-z0-9-]+$", name)) &&
      can(cidrnetmask("${node.ip}/32")) &&
      can(regex("(?i)^([0-9a-f]{2}:){5}[0-9a-f]{2}$", node.mac)) &&
      node.vcpu >= 2 && floor(node.vcpu) == node.vcpu &&
      node.memory >= 4096 && floor(node.memory) == node.memory
    ])
    error_message = "Nodes need unique talos- prefixed names, valid IPv4/MAC addresses, >=2 integer vCPUs and >=4096 MiB RAM."
  }

  validation {
    condition = (
      length(distinct([for node in var.control_planes : node.ip])) == length(var.control_planes) &&
      length(distinct([for node in var.control_planes : lower(node.mac)])) == length(var.control_planes)
    )
    error_message = "Node IP and MAC addresses must be unique."
  }
}

variable "autostart" {
  description = "Start Talos VMs automatically when the hypervisor boots."
  type        = bool
  default     = true
}
