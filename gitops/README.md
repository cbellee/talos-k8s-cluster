# Talos GitOps setup

Flux reconciles `cbellee/talos-k8s-cluster`, branch `main`, from
`gitops/clusters/talos-k8s-cluster`. [Terraform bootstrap](../tf-gitops/README.md)
installs Flux and its credentials; Flux owns platform, TLS and applications.
Cilium remains exclusively managed by [tf-cilium](../tf-cilium).

Run [deploy.sh](../deploy.sh) from the prepared Linux host to provision and
verify the complete setup. See [the root guide](../README.md) for prerequisites.

## Automatic dependency order

All checked-in layers are enabled (`spec.suspend: false`). No activation edits
or scripted Git commits changing suspension flags are needed.

| Flux Kustomization | Contents | Readiness gate |
| --- | --- | --- |
| gateway-api-crds | Gateway API v1.6.3 standard CRDs; pruning disabled | Cilium GatewayClass accepted for its current generation |
| platform | Local-path, Dapr, cert-manager, monitoring, BGP/IPAM and DNS controller | Depends on gateway-api-crds; waits for workloads |
| tls | Internal CA and ClusterIssuer | Depends on platform |
| apps | Colour servers, photo stack and Grafana Gateway | Depends on platform, tls and gateway-api-crds |
| printshop | Independent [printshop-gitops](https://github.com/cbellee/printshop-gitops) source and release in the `printshop` namespace | Depends on platform, tls and gateway-api-crds |

Printshop's registration is
[`clusters/talos-k8s-cluster/printshop.yaml`](./clusters/talos-k8s-cluster/printshop.yaml).
Its application manifests and SOPS-encrypted credentials live in the separate
repository, while the Helm chart and images live in `printshop-api` and
`printshop-spa`. It owns its own PostgreSQL, RabbitMQ, PVCs and Gateway at
`https://printshop.talos.internal.bellee.net` (`172.16.0.7`). It does not change
the photo application or its dependencies. The `printshop` Flux Kustomization
is independent of the existing `apps` layer.

During a fresh install, the entrypoint first installs Cilium without Gateway
API. Terraform provisions `flux-system/sops-age` before bootstrapping Flux,
which installs the pinned Gateway API CRDs. The entrypoint waits for their
establishment, then reapplies Cilium with Gateway API enabled and restarts the
agent/operator when required. The accepted GatewayClass releases the platform
gate; TLS and apps follow through Flux dependencies.

The Gateway API Kustomization uses explicit `healthChecks` and
`healthCheckExprs`, not `wait: true`: Flux ignores explicit health checks when
`wait` is enabled. The CRDs can therefore be installed while the readiness
gate waits for Cilium, without allowing platform to start prematurely.

Grafana's Gateway belongs to apps so platform readiness does not depend on
the TLS issuer. Dapr's HelmRelease waits for the local-path HelmRelease.
Flux reads remote Git, not local changes. Commit and push configuration changes
before deploying; the entrypoint requires a clean checkout matching `origin/main`.

The photo HelmRelease uses `RetryOnFailure` for installs and upgrades, retrying
failed actions every minute without uninstall/rollback remediation. A transient
startup failure can therefore recover without manually resetting Flux's failure
counter or deleting the workloads. Readiness checks remain enabled: persistent
failures stay visible and the deployment still times out rather than reporting
success. Retries do not make RabbitMQ storage durable.

## Testing RAW image uploads

The photo stack selects `feature-raw-image-uploads` tags for
`ghcr.io/cbellee/photo`, `ghcr.io/cbellee/resize` and
`ghcr.io/cbellee/photo-spa`. Blobemu, RabbitMQ and infrastructure image tags
are unchanged.

The photo chart source tracks the backend's `feature/raw-image-uploads`
branch so the resize worker gets the RAW runtime's 1 GiB memory limit and
writable temporary volumes. The HelmRelease uses `reconcileStrategy: Revision`
to pick up chart changes even when the chart version is unchanged.

These are moving image tags with `Always` pull policies. A new image pushed
under the same tag does not itself trigger a Kubernetes rollout; use a new
commit-specific tag/digest or explicitly restart the affected deployments
when retesting subsequent builds.

Flux still tracks this GitOps repository's `main` branch. Local edits or
pushes to a GitOps feature branch alone do not change the cluster; the
configuration must reach the tracked branch (or Flux must explicitly be
pointed at the test branch) before it can reconcile it.

## Storage and credentials

- Talos provides `UserVolumeConfig` named `local-path`, with
  `volumeType: directory`, at `/var/mnt/local-path` on EPHEMERAL. This storage
  is node-local, not replicated or a backup.
- Local-path and monitoring namespaces allow privileged pods for storage
  helpers and node-exporter. Application namespaces do not receive this exception.
- Blobemu uses the static `blobemu-nfs` PV backed by
  `syn-nas-01.internal.bellee.net:/volume1/k8s-blobemu`. Its StatefulSet creates
  `photo/blobemu-data-blobemu-0`, a 5Gi `ReadWriteOnce` claim with class
  `nfs-static`; no dynamic provisioner or StorageClass resource is required.
  The PV is reserved for that claim, uses `Retain`, and is excluded from Flux
  pruning. The 5Gi request does not enforce a NAS quota. Keep one replica,
  configure NAS backups, and allow node access to NFS and resolution of the
  NAS hostname. NFS protocol negotiation is left to the client and server.
- RabbitMQ still uses `emptyDir`: its data is lost when its pod is recreated.
  Arrange backups and persistent storage before relying on durable messaging.
- SOPS-encrypted Secrets use the public recipient in
  [`.sops.yaml`](../.sops.yaml). Configure the matching local age key path in
  `tf-gitops/terraform.tfvars`. The entrypoint verifies both encrypted Secrets
  can be decrypted without printing them; Terraform provisions the key as
  `flux-system/sops-age`.
- Terraform state contains the age private key and Flux SSH private key.
  Protect state, plans and backups with access controls and encryption.
  `sensitive` hides display but does not encrypt these files.
- The GitHub token is used only by the runner to register a repository-scoped
  deploy key. Flux uses that SSH key; it does not need the GitHub token.
- Application and DNS-controller images are publicly pullable. Photo, resize
  and SPA use the RAW feature tags described above; the TLS-enabled DNS-controller
  image is pinned by digest. Private images and external Git sources require
  their own credentials.

### Migrating an existing blobemu StatefulSet

The previous blobemu configuration used `emptyDir`. Kubernetes cannot update
`volumeClaimTemplates` on an existing StatefulSet. With no uploads to preserve,
after committing and pushing these manifests, reconcile the apps layer to
create the PV, then delete only the old blobemu StatefulSet and reconcile Helm:

```bash
flux reconcile kustomization apps -n flux-system --with-source
kubectl -n photo delete statefulset blobemu
flux reconcile helmrelease photo-api -n photo --with-source
kubectl -n photo wait --for=jsonpath='{.status.phase}'=Bound \
  pvc/blobemu-data-blobemu-0 --timeout=2m
kubectl -n photo rollout status statefulset/blobemu --timeout=5m
```

Use the cluster kubeconfig as shown under routine checks below. The initial
Helm upgrade may report an immutable-field error until the old StatefulSet is
deleted. This migration discards old `emptyDir` data and briefly interrupts
blobemu; do not use it if uploads need preserving.

## Networking and router access

The LoadBalancer pool is `172.16.0.0/16`; DNS names use
`talos.internal.bellee.net`. The router stack discovers actual PodCIDRs before
applying inbound filters, so allocation order after bootstrap is not assumed.

Keep the explicit read-only `/sys/fs/bpf` mount in
[Cilium values](../tf-cilium/cilium-values.yaml). Talos owns this filesystem;
the chart omits its default Envoy mount when `bpf.autoMount.enabled` is false.
Without the explicit mount, Envoy cannot initialize policy resources and pod
network creation can time out.

Prepare [router HTTPS and API-SSL access](../tf-mikrotik/README.md) before
deployment. The DNS controller uses binary API-SSL on TCP 8729, not Terraform's
HTTPS REST listener. Its encrypted Secret must contain credentials and the
public router CA mounted by the Deployment. Certificate trust and hostname
verification are mandatory.

The router uses `talos-rest-https` with TLS 1.2 and an API-SSL allowlist of
`192.168.89.30/32`, `192.168.89.31/32`, `192.168.89.32/32` and the Linux runner
`192.168.88.108/32`. Keep the runner's DHCP address stable or update the allowlist.
The DNS user needs `read`, `write` and `api` permissions. No private router key
belongs in Git. Shared BGP objects and router management-service configuration
are prerequisites, not resources owned by the peers stack.

## Client CA trust

The entrypoint waits for the internal CA and issuer, then exports only the
public root certificate to a uniquely named file under the ignored
`tf-k8s-cluster/artifacts` directory. It verifies HTTPS with that CA without
changing the runner's system trust store.

Install the printed public certificate in the trust stores of clients accessing
the applications:

- **Ubuntu:** copy it to `/usr/local/share/ca-certificates/talos-internal-ca.crt`
  and run `sudo update-ca-certificates`.
- **macOS:** import it into Keychain Access's **System** keychain, then set the
  imported certificate's **Trust** to **Always Trust**. Restart the browser.

Never export `tls.key` for client trust. Monitor certificate expiry; a renewed
root must also be distributed to clients.

To export another copy, preserve existing certificates:

```bash
export KUBECONFIG="$PWD/tf-k8s-cluster/artifacts/kubeconfig"
set -o pipefail
ca_file="$(mktemp "$PWD/tf-k8s-cluster/artifacts/internal-ca.XXXXXX.crt")"
kubectl -n cert-manager get secret internal-ca \
  -o jsonpath='{.data.tls\.crt}' |
  base64 --decode > "$ca_file"
openssl x509 -in "$ca_file" -noout -subject -issuer -dates -fingerprint -sha256
```

## Addresses and routine checks

| Endpoint | LoadBalancer IP |
| --- | --- |
| colourserver-blue | 172.16.0.0 |
| colourserver-green | 172.16.0.1 |
| colourserver-blue.gateway | 172.16.0.2 |
| photo-api | 172.16.0.3 |
| grafana | 172.16.0.4 |
| colourserver-green.gateway | 172.16.0.5 |
| photo | 172.16.0.6 |

Each name has the `talos.internal.bellee.net` suffix. HTTPS is exposed through
the colourserver Gateway names, Grafana and photo. The colourserver Services
also expose HTTP directly; the photo-api Service exposes port 8080.

```bash
export KUBECONFIG="$PWD/tf-k8s-cluster/artifacts/kubeconfig"
flux get kustomizations -A
flux get helmreleases -A
kubectl get pods -A
kubectl get ciliumbgpnodeconfigs -o yaml
kubectl get services,gateway,httproute,certificates -A
dig @192.168.89.1 photo.talos.internal.bellee.net +short
curl --cacert /path/to/internal-ca.crt https://photo.talos.internal.bellee.net/
```

The entrypoint checks three established BGP sessions, seven router DNS records
and four HTTPS Gateway responses. LoadBalancer allocation alone does not
establish router reachability.
