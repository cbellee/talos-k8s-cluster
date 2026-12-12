# Talos MikroTik peers

This root manages only three new BGP connections and their inbound filters.
It references the existing `bgp-1` instance and `k8s-cluster-template` by name.
Those shared objects remain owned by the original router Terraform stack.
Never copy that stack's state or import the shared objects here.

Connections use the router's `192.168.89.1` address and ASN 64512:

| Peer | Node address | Current Kubernetes pod CIDR |
| --- | --- | --- |
| talos-cp-01 | 192.168.89.30 | 10.244.1.0/24 |
| talos-cp-02 | 192.168.89.31 | 10.244.2.0/24 |
| talos-cp-03 | 192.168.89.32 | 10.244.0.0/24 |

Verify the actual pod CIDRs before applying, especially after recreating a
cluster. Override `talos_nodes` if assignments differ:

```bash
kubectl --context=admin@talos-k8s-cluster get nodes \
  -o custom-columns=NAME:.metadata.name,PODCIDR:.spec.podCIDR
```

Each inbound filter accepts only service `/32` routes within `172.16.0.0/16`
and that peer's exact pod CIDR, then rejects everything else. The existing
template's outbound policy is inherited unchanged. Connections default to
disabled until `enable_peers = true` is explicitly configured.

## Preparation

The RouterOS provider requires a reachable HTTPS REST endpoint with a trusted
certificate. Configure a management-only endpoint and an appropriate router
account; do not expose management to WAN or disable TLS verification.

```bash
cp tf-mikrotik/terraform.tfvars.example tf-mikrotik/terraform.tfvars
# Edit the ignored file with local credentials and CA path.
terraform -chdir=tf-mikrotik init
terraform -chdir=tf-mikrotik validate
terraform -chdir=tf-mikrotik plan
```

Do not apply yet if the named connections already exist.

## Import peers added manually

Find only the three new connection IDs in the router terminal:

```routeros
:put [/routing/bgp/connection get [find where name="peer-to-talos-cp-01"] .id]
:put [/routing/bgp/connection get [find where name="peer-to-talos-cp-02"] .id]
:put [/routing/bgp/connection get [find where name="peer-to-talos-cp-03"] .id]
```

Substitute those IDs below:

```bash
terraform -chdir=tf-mikrotik import 'routeros_routing_bgp_connection.talos_peers["talos-cp-01"]' '<ID-01>'
terraform -chdir=tf-mikrotik import 'routeros_routing_bgp_connection.talos_peers["talos-cp-02"]' '<ID-02>'
terraform -chdir=tf-mikrotik import 'routeros_routing_bgp_connection.talos_peers["talos-cp-03"]' '<ID-03>'
```

The plan will add the inbound filters and attach them to imported peers.
With the default `enable_peers = false`, it also disables imported peers.
Review all changes before approving; this root must not create, change or
delete the shared instance/template or the old worker connections.

## Cutover

Stop old-cluster workloads/Flux and disable the old worker BGP connections
before enabling the new ones. The reused LoadBalancer pool and pod CIDRs
overlap the old cluster; simultaneous advertisements are not a safe migration.

Set `enable_peers = true` in the ignored variables file, then:

```bash
terraform -chdir=tf-mikrotik plan
terraform -chdir=tf-mikrotik apply
```

No router apply is included in `deploy.sh` or Flux bootstrap.
On the router, inspect `/routing bgp session print detail` and
`/routing route print detail where bgp`. Sessions require the Cilium BGP
resources in the GitOps platform layer before they can establish.
