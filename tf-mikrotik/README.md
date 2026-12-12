# Talos MikroTik peers

This root manages only three new BGP connections and their inbound filters.
It references the existing `bgp-1` instance and `k8s-cluster-template` by name.
Those shared objects remain owned by the original router Terraform stack.
Never copy that stack's state or import the shared objects here.

This root pins `shinbunbun/routeros` 2.2.0 for RouterOS 7.22+ BGP compatibility.
The official provider's 1.99.1 release sends the removed `add-path-out` parameter
even when it is not configured, causing peer updates to fail. The pinned fork
omits that removed parameter when unset or at its default. The original router
stack's provider and state are not changed.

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
and that peer's exact pod CIDR, then rejects everything else. Connections
explicitly preserve their existing `default-originate=always` and
`redistribute=connected,static` outbound settings while referencing the shared
template unchanged. Connections default to disabled until `enable_peers = true`
is explicitly configured. Keepalives are explicitly 30 seconds, matching
Cilium's default and staying below its 90-second hold timer instead of using
the provider's three-minute keepalive default.

## Preparation

The RouterOS provider requires a reachable HTTPS REST endpoint with a trusted
certificate. Configure a management-only endpoint and an appropriate router
account; do not expose management to WAN or disable TLS verification.

If `www-ssl` is disabled or has no certificate, prepare HTTPS before importing.
The following example creates a dedicated router CA and server certificate.
Check that `talos-rest-ca` and `talos-rest-https` do not already exist before
running it; do not replace existing certificates.

```routeros
/certificate add name=talos-rest-ca common-name=talos-rest-ca key-usage=key-cert-sign,crl-sign days-valid=3650
/certificate sign talos-rest-ca
:delay 3s
/certificate add name=talos-rest-https common-name=192.168.88.1 subject-alt-name=IP:192.168.88.1 key-usage=digital-signature,key-encipherment,tls-server days-valid=365
/certificate sign talos-rest-https ca=talos-rest-ca
:delay 3s
/certificate export-certificate talos-rest-ca type=pem file-name=talos-rest-ca
/ip service set [find where name="www-ssl"] certificate=talos-rest-https tls-version=only-1.2 available-from=192.168.88.108/32 disabled=no
```

The allowlist uses this runner's currently selected source IP. Recheck with
`ip route get 192.168.88.1` before enabling the service, and update the allowlist
if DHCP changes that IP. Keep WAN input-drop rules; the service allowlist does
not hide the port or replace a firewall. Do not add a WAN allow rule or forward.
These commands do not modify the existing HTTP service or its clients.

Download only `talos-rest-ca.crt` from WinBox Files to a location outside the
repository, such as `$HOME/.config/mikrotik/talos-rest-ca.crt`. No export
passphrase is supplied, so no private key is exported. Set
`router_ca_certificate` to the absolute local path and keep `insecure = false`.
The server certificate expires after one year and must be renewed.

Verify certificate trust without sending credentials:

```bash
curl --cacert "$HOME/.config/mikrotik/talos-rest-ca.crt" \
  --max-time 10 -I https://192.168.88.1/rest/system/resource
```

An authentication or method error is expected without credentials; connection
or TLS errors must be resolved before importing. The REST user's group needs
`read,write,api,rest-api` for this stack. Do not paste its password into chat.

For first-time setup, copy the example only if the local variables file does
not already exist. Do not overwrite a configured file. Then edit its endpoint,
credentials and actual CA path before planning or importing:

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
:put [/routing/bgp/connection find where name="peer-to-talos-cp-01"]
:put [/routing/bgp/connection find where name="peer-to-talos-cp-02"]
:put [/routing/bgp/connection find where name="peer-to-talos-cp-03"]
```

`find` returns internal IDs directly; `.id` is not a property for `get`.
Each command must return exactly one ID, typically `*` followed by hexadecimal
digits. Resolve missing or duplicate peer names before importing.

Substitute those IDs below:

```bash
terraform -chdir=tf-mikrotik import 'routeros_routing_bgp_connection.talos_peers["talos-cp-01"]' '<ID-01>'
terraform -chdir=tf-mikrotik import 'routeros_routing_bgp_connection.talos_peers["talos-cp-02"]' '<ID-02>'
terraform -chdir=tf-mikrotik import 'routeros_routing_bgp_connection.talos_peers["talos-cp-03"]' '<ID-03>'
```

The plan will add the inbound filters and attach them to imported peers.
It can also make previously unset provider defaults explicit, including BGP
ports and connection options, and set the Cilium-compatible keepalive timer;
review those changes before applying.
With the default `enable_peers = false`, it also disables imported peers.
Review all changes before approving; this root must not create, change or
delete the shared instance/template or the old worker connections.

### Migrating an existing Talos router state

If this root was initialized with `terraform-routeros/routeros`, securely back
up its state before switching providers. Keep the existing resource IDs:

```bash
terraform -chdir=tf-mikrotik init -upgrade
terraform -chdir=tf-mikrotik state replace-provider \
  registry.terraform.io/terraform-routeros/routeros \
  registry.terraform.io/shinbunbun/routeros
terraform -chdir=tf-mikrotik init -upgrade
terraform -chdir=tf-mikrotik plan
```

Do not repeat completed imports or apply saved plans created with the old
provider. A partial apply may already have created the filter rules; review the
new plan instead of recreating them.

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
