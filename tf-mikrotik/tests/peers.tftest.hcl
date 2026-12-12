mock_provider "routeros" {}
mock_provider "kubernetes" {}

variables {
  router_hosturl  = "https://router.example.test"
  router_username = "test"
  router_password = "test-not-a-credential"
  enable_peers    = false
  discover_pod_cidrs = false
}

run "disabled_peers_with_scoped_imports" {
  command = plan
  assert {
    condition = (
      length(routeros_routing_bgp_connection.talos_peers) == 3 &&
      alltrue([for name, peer in routeros_routing_bgp_connection.talos_peers :
        peer.disabled &&
        peer.name == "peer-to-${name}" &&
        peer.instance == var.bgp_instance_name &&
        toset(peer.templates) == toset([var.bgp_template_name]) &&
        peer.output[0].default_originate == "always" &&
        peer.output[0].redistribute == "connected,static" &&
        peer.keepalive_time == "30s" &&
        peer.local[0].address == var.router_address &&
        peer.remote[0].address == "${var.talos_nodes[name].address}/32" &&
        peer.input[0].filter == routeros_routing_filter_rule.talos_in[name].chain &&
        strcontains(routeros_routing_filter_rule.talos_in[name].rule, var.talos_nodes[name].pod_cidr) &&
        endswith(routeros_routing_filter_rule.talos_in[name].rule, "reject;")
      ])
    )
    error_message = "Create only Talos peers with scoped inbound routes, preserved outbound policy and Cilium-compatible keepalives, disabled until explicit cutover."
  }
}

run "enable_after_cutover" {
  command = plan
  variables {
    enable_peers = true
  }
  assert {
    condition     = alltrue([for peer in routeros_routing_bgp_connection.talos_peers : !peer.disabled])
    error_message = "The explicit enable_peers flag should enable all Talos peers."
  }
}

  run "discover_reassigned_pod_cidrs" {
    command = plan
    variables {
      discover_pod_cidrs = true
    }
    override_data {
      target = data.kubernetes_nodes.control_planes[0]
      values = {
        nodes = [
          {
            metadata = [{ name = "talos-cp-01" }]
            spec     = [{ pod_cidr = "10.244.0.0/24" }]
            status   = [{ addresses = [{ type = "InternalIP", address = "192.168.89.30" }] }]
          },
          {
            metadata = [{ name = "talos-cp-02" }]
            spec     = [{ pod_cidr = "10.244.1.0/24" }]
            status   = [{ addresses = [{ type = "InternalIP", address = "192.168.89.31" }] }]
          },
          {
            metadata = [{ name = "talos-cp-03" }]
            spec     = [{ pod_cidr = "10.244.2.0/24" }]
            status   = [{ addresses = [{ type = "InternalIP", address = "192.168.89.32" }] }]
          },
        ]
      }
    }
    assert {
      condition = (
        strcontains(routeros_routing_filter_rule.talos_in["talos-cp-01"].rule, "dst == 10.244.0.0/24") &&
        strcontains(routeros_routing_filter_rule.talos_in["talos-cp-02"].rule, "dst == 10.244.1.0/24") &&
        strcontains(routeros_routing_filter_rule.talos_in["talos-cp-03"].rule, "dst == 10.244.2.0/24")
      )
      error_message = "Inbound filters must follow actual PodCIDR assignments after a fresh bootstrap."
    }
  }

  run "reject_missing_nodes" {
    command = plan
    variables {
      discover_pod_cidrs = true
    }
    override_data {
      target = data.kubernetes_nodes.control_planes[0]
      values = { nodes = [] }
    }
    expect_failures = [routeros_routing_filter_rule.talos_in]
  }
