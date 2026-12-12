mock_provider "routeros" {}

variables {
  router_hosturl  = "https://router.example.test"
  router_username = "test"
  router_password = "test-not-a-credential"
  enable_peers    = false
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
    error_message = "The explicit cutover flag should enable all Talos peers."
  }
}
