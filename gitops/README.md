# Talos GitOps migration

Target: `cbellee/talos-k8s-cluster`, branch `main`, entrypoint
`gitops/clusters/talos-k8s-cluster`. Cilium's Helm release remains owned only
by `tf-cilium`; Flux must not install a second copy.

This is a replacement-cluster cutover, not a simultaneous deployment.
The pool remains `172.16.0.0/16`. DNS names use the explicitly selected
`talos.internal.bellee.net` suffix, not the old cluster's names.
There is no automatic traffic or DNS cutover for clients using old hostnames.

## Layers and gates

| Flux Kustomization | Initial state | Contents/dependencies |
| --- | --- | --- |
| gateway-api-crds | Active | Gateway API v1.6.3 standard CRDs; pruning disabled |
| platform | Suspended | Local-path, Dapr, cert-manager, monitoring, BGP/IPAM and DNS controller |
| tls | Suspended | Internal CA and ClusterIssuer; depends on platform |
| apps | Suspended | Colour servers, photo stack and Grafana Gateway; depends on platform, TLS and CRDs |

The generated Flux files come from Flux CLI 2.9.1, not the old cluster's
bootstrap output. Bootstrap installs controllers and the active CRD layer;
it must not start applications or the DNS controller while gates are closed.

Grafana's Gateway is in the apps layer to avoid a dependency cycle between
platform readiness and the TLS issuer that depends on platform readiness.
Dapr's HelmRelease waits for the local-path HelmRelease.

## Storage, secrets and certificates

- Talos configuration adds `UserVolumeConfig` named `local-path` with
  `volumeType: directory`. It exposes `/var/mnt/local-path` from EPHEMERAL
  without partitioning/formatting another disk. The provisioner uses that path.
  Verify the volume is ready before resuming platform reconciliation.
- Local-path and monitoring namespaces allow privileged pods because storage
  helpers and node-exporter require host access. This exception is not added
  to application namespaces.
- No old PVC data is copied. Back up/restore required data before cutover.
  The source photo HelmRelease uses `emptyDir` for RabbitMQ and blobemu; that
  behavior is retained and data is lost when those pods are recreated.
- The SOPS-encrypted Secrets retain their original credentials and public
  recipient in `.sops.yaml`. The DNS-controller Secret additionally contains
  the router's public CA; the obsolete `insecure` flag is removed.
  Provision the matching age private key
  as `flux-system/sops-age` out of band. Never commit the private key or
  decrypt Secrets in place inside this repository.
- The photo stack uses public GHCR images, so no image pull Secret is required.
  Photo and resize are pinned to the published `1.0.0-117061d` builds; those
  repositories do not supply a `latest` tag. Update the tags explicitly when
  upgrading. No registry token or GitHub token is committed.
  If the external `photo-api` GitRepository is private, configure its source
  authentication too; the target repository's deploy key does not grant
  access to another private repository automatically.
- This migration deliberately creates a new internal root CA. Do not copy
  the old CA Secret. Clients must trust the new root before using the HTTPS
  endpoints; the public certificate can be exported after TLS reconciliation.

## Before a clean rebuild

Finish preparation without activating the migration:

- Commit and push the migration with platform, TLS and apps still suspended.
- Have the existing SOPS age key available outside the repository. It does
  not belong in Git or a Terraform variable file. Public images do not need
  GHCR credentials.
- Keep `enable_gateway_api = false` (or omit it) for the initial Cilium install.
  A value of `true` retained from an earlier deployment must be reset before
  installing into a fresh cluster without Gateway API CRDs.
- Back up any old-cluster application data that must survive cutover. The
  old cluster can keep running during the gated Flux/CRD bootstrap.

The fresh Terraform deployment includes the Talos directory volume, so it
does not need the separate configuration-only apply described below.
Use its newly generated kubeconfig and talosconfig, not credentials merged
from the previous cluster. Recheck node pod CIDRs before applying router filters.

## Preparation and review

Run the following from the repository root and select its generated kubeconfig
for subsequent Flux commands:

```bash
export KUBECONFIG="$PWD/tf-k8s-cluster/artifacts/kubeconfig"
kubectl config current-context
```

1. Commit and push the reviewed migration files. Flux reads remote Git, not
   local changes. Keep `suspend: true` in platform, TLS and apps initially.
2. Apply the Talos directory-volume configuration through the cluster root:

   ```bash
   terraform -chdir=tf-k8s-cluster plan
   terraform -chdir=tf-k8s-cluster apply
   export TALOSCONFIG="$PWD/tf-k8s-cluster/artifacts/talosconfig"
   talosctl -n 192.168.89.30,192.168.89.31,192.168.89.32 get volumestatus
   ```

   Review that only configuration changes are planned. Stop if VMs, existing
   disks or secrets would be replaced. Do not reset or bootstrap etcd again.
3. Configure/import the new router peers as documented in
   [tf-mikrotik](../tf-mikrotik/README.md), initially disabled.
4. Back up application data and prepare to stop the old cluster's
   GitOps/workloads and BGP advertisements at cutover. Do not destroy old
   disks. The old nodes must not continue advertising `10.244.0.0/16` subnets
   or reused service addresses when the new platform layer is activated.

## Bootstrap Flux and Gateway API

The helper fixes kubeconfig to the generated Talos file and refuses another
context. It installs resources and writes bootstrap commits to GitHub, so run
it only after reviewing and pushing the migration:

```bash
export GITHUB_TOKEN="$(gh auth token)"
./gitops/scripts/bootstrap_flux.sh
```

Provision the matching existing age key after `flux-system` exists, using a
key file outside the repository:

```bash
kubectl --context=admin@talos-k8s-cluster -n flux-system create secret generic sops-age \
  --from-file=age.agekey="$HOME/.config/sops/age/keys.txt" \
  --dry-run=client -o yaml |
  kubectl --context=admin@talos-k8s-cluster apply -f -
```

Skip this step for the current public images. If you later use private images,
set `photoApi.imagePullSecrets` and/or `resizeApi.imagePullSecrets` in the
HelmRelease values to `[{name: ghcr-pull-secret}]`, then provision that Secret
before resuming apps. If Docker already has working GHCR credentials in its
default configuration, copy only that registry entry, not credentials for
other registries. These commands do not start apps:

```bash
set -o pipefail
kubectl --context=admin@talos-k8s-cluster create namespace photo \
  --dry-run=client -o yaml |
  kubectl --context=admin@talos-k8s-cluster apply -f -

jq -e '.auths["ghcr.io"] | select(.auth != null) | {auths: {"ghcr.io": .}}' \
  "$HOME/.docker/config.json" |
  kubectl --context=admin@talos-k8s-cluster -n photo create secret generic ghcr-pull-secret \
    --type=kubernetes.io/dockerconfigjson \
    --from-file=.dockerconfigjson=/dev/stdin --dry-run=client -o yaml |
  kubectl --context=admin@talos-k8s-cluster apply -f -
```

This requires a stored `auth` entry, not a Docker credential helper. If it is
absent, authenticate Docker to GHCR first with a token permitted to pull the
photo and resize images. Never print or commit the token or Secret manifest.

Check `flux get kustomizations -A` for `gateway-api-crds` readiness.
The Terraform Cilium values explicitly mount Talos's existing `/sys/fs/bpf`
into Envoy read-only with host-to-container propagation. Keep this mount:
the chart omits its default Envoy BPF mount when `bpf.autoMount.enabled` is
false, which prevents Envoy policy initialization and can block pod networking.
Then add `enable_gateway_api = true` to the ignored
`tf-cilium/terraform.tfvars` and apply:

```bash
terraform -chdir=tf-cilium plan
terraform -chdir=tf-cilium apply
kubectl --context=admin@talos-k8s-cluster -n kube-system rollout restart deployment/cilium-operator
kubectl --context=admin@talos-k8s-cluster -n kube-system rollout restart daemonset/cilium
kubectl --context=admin@talos-k8s-cluster -n kube-system rollout status deployment/cilium-operator --timeout=5m
kubectl --context=admin@talos-k8s-cluster -n kube-system rollout status daemonset/cilium --timeout=5m
kubectl --context=admin@talos-k8s-cluster get gatewayclass cilium
```

Persist the variable in the ignored file: a one-time `-var` flag alone would
allow a later `deploy.sh` run to disable Gateway API again.

## Resume the cutover layers

The DNS controller requires a separately published TLS-enabled image, pinned
by digest, and the public router CA mounted from its encrypted Secret. It
connects to the binary API-SSL service on port 8729, not the HTTPS REST listener
used by Terraform. Certificate trust and host verification are mandatory.
Configure API-SSL with the existing `talos-rest-https` certificate and TLS 1.2,
allowing only `192.168.89.30/32`, `192.168.89.31/32`, `192.168.89.32/32` and the
Ubuntu runner `192.168.88.108/32`. The runner's DHCP address must remain stable
or the allowlist must be updated. This does not disable the separate plaintext
API service used by other clients. The DNS user needs `read`, `write` and `api`
permissions; REST-only permissions are insufficient.

After confirming old advertisements are stopped and required secrets exist:

1. Enable/apply the new router peers after stopping the old advertisements.
   Sessions can remain pending until the platform layer configures Cilium.
2. Change platform's `spec.suspend` to `false` in
   `clusters/talos-k8s-cluster/infrastructure.yaml`; commit and push.
3. Wait for `platform` to become Ready and verify all three BGP sessions.
4. Change TLS's suspend flag to `false`; commit, push and wait for `tls` to
   become Ready. Export the new root's public certificate and distribute it
   to clients before relying on HTTPS:

   ```bash
   kubectl --context=admin@talos-k8s-cluster -n cert-manager get secret internal-ca \
     -o jsonpath='{.data.tls\.crt}' |
     base64 --decode > tf-k8s-cluster/artifacts/internal-ca.crt
   openssl x509 -in tf-k8s-cluster/artifacts/internal-ca.crt \
     -noout -subject -issuer -fingerprint -sha256
   ```

   Only the public certificate is exported; never export `tls.key` for
   client trust. The artifacts directory is excluded from Git.
5. Change apps' suspend flag to `false`; commit, push and wait for `apps`.

Declare these changes in Git. A manual `flux resume` alone can be undone by
the parent reconciliation while Git still says `suspend: true`.

## Addresses and checks

The requested service addresses are pinned from the supplied router export:

| Endpoint | IP |
| --- | --- |
| colourserver-blue | 172.16.0.0 |
| colourserver-green | 172.16.0.1 |
| colourserver-blue.gateway | 172.16.0.2 |
| photo-api | 172.16.0.3 |
| grafana | 172.16.0.4 |
| colourserver-green.gateway | 172.16.0.5 |
| photo | 172.16.0.6 |

Each name uses the `talos.internal.bellee.net` suffix. Both colour Gateway
manifests are included so their existing addresses have declared owners.

```bash
flux get kustomizations -A
flux get helmreleases -A
kubectl --context=admin@talos-k8s-cluster get ciliumbgppeerconfigs,ciliumbgpclusterconfigs,ciliumbgpadvertisements
kubectl --context=admin@talos-k8s-cluster get services,gateway,httproute -A
```

Check router route filters, DNS answers and HTTPS using the trusted root CA.
LoadBalancer allocation alone does not establish router reachability.
No original router objects, old-cluster workloads, or CA trust settings are
changed automatically by this port.
