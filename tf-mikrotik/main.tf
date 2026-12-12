data "kubernetes_nodes" "control_planes" {
  count = var.discover_pod_cidrs ? 1 : 0
  metadata {
    labels = {
      "node-role.kubernetes.io/control-plane" = ""
    }
  }
}

locals {
  discovered_nodes = var.discover_pod_cidrs ? {
    for node in data.kubernetes_nodes.control_planes[0].nodes :
    node.metadata[0].name => {
      pod_cidr = node.spec[0].pod_cidr
      addresses = [
        for address in node.status[0].addresses :
        address.address if address.type == "InternalIP"
      ]
    }
  } : {}
  talos_nodes = {
    for name, node in var.talos_nodes : name => {
      address  = node.address
      pod_cidr = var.discover_pod_cidrs ? try(local.discovered_nodes[name].pod_cidr, "") : node.pod_cidr
    }
  }
}

resource "routeros_routing_filter_rule" "talos_in" {
  for_each = local.talos_nodes
  chain    = "${each.key}-in"
  comment  = "Talos ${each.key}: service /32s and this node's pod CIDR only"
  rule     = "if (dst in ${var.loadbalancer_cidr} && dst-len == 32) { accept; } if (dst == ${each.value.pod_cidr}) { accept; } reject;"

  lifecycle {
    precondition {
      condition = (
        can(cidrnetmask(each.value.pod_cidr)) &&
        length(distinct([for node in local.talos_nodes : node.pod_cidr])) == 3 &&
        (!var.discover_pod_cidrs || try(contains(local.discovered_nodes[each.key].addresses, each.value.address), false))
      )
      error_message = "Each expected Talos control-plane node must exist with its configured internal IP and an assigned IPv4 PodCIDR."
    }
  }
}

resource "routeros_routing_bgp_connection" "talos_peers" {
  for_each      = var.talos_nodes
  name          = "peer-to-${each.key}"
  as            = var.router_as
  instance      = var.bgp_instance_name
  templates     = [var.bgp_template_name]
  routing_table = "main"
  disabled      = !var.enable_peers
  # Avoid the provider's 3m default exceeding Cilium's 90s hold timer.
  keepalive_time = "30s"

  local {
    role    = "ibgp"
    address = var.router_address
  }
  remote {
    address = "${each.value.address}/32"
    as      = var.router_as
  }
  input {
    filter = routeros_routing_filter_rule.talos_in[each.key].chain
  }
  output {
    default_originate = "always"
    redistribute      = "connected,static"
  }
}
