# Talos Kubernetes cluster

Three-node Talos Linux Kubernetes cluster on KVM/libvirt. Terraform provisions
the VMs, Talos configuration and Cilium. [Flux GitOps](./gitops/README.md)
manages platform services, TLS and applications. A separate
[MikroTik stack](./tf-mikrotik/README.md) manages BGP peers and inbound filters.
Run `./deploy.sh` to coordinate the Terraform stages and verify the full setup.

## Topology

| VM | IPv4 | vCPUs | RAM | Disk | Role |
| --- | --- | --- | --- | --- | --- |
| talos-cp-01 | 192.168.89.30 | 4 | 6 GiB | 100 GiB | control plane + workloads |
| talos-cp-02 | 192.168.89.31 | 4 | 6 GiB | 100 GiB | control plane + workloads |
| talos-cp-03 | 192.168.89.32 | 4 | 6 GiB | 100 GiB | control plane + workloads |

- Existing bridge: `br0`; gateway/DNS: `192.168.89.1`.
- API VIP: `192.168.89.253:6443`, announced by Talos on `eth0`.
- All three nodes run etcd and accept workloads; no separate workers.
- Three VMs on one hypervisor tolerate one VM failure, **not hypervisor failure**.
- Talos **v1.14.8**, Kubernetes **1.36.6**, Cilium **1.20.5**.

## Terraform layout

- [tf-k8s-cluster](./tf-k8s-cluster): libvirt disks/domains, Image Factory
  schematic with `siderolabs/qemu-guest-agent`, static NoCloud networking,
  Talos machine configuration, one-time etcd bootstrap and private configs.
- [tf-cilium](./tf-cilium): native Helm provider manages Cilium after the
  Kubernetes API exists. Separate state avoids first-apply provider
  initialization and destroy-order problems. No targeted apply is needed.
- [Cilium values](./tf-cilium/cilium-values.yaml): kube-proxy replacement,
  Kubernetes IPAM, Talos-owned cgroup/BPF mounts, no `SYS_MODULE`, KubePrism
  at `localhost:7445`, two operators, Hubble, BGP and an explicit read-only
  BPF filesystem mount for Envoy.
- [tf-mikrotik](./tf-mikrotik): three BGP peer connections and filters;
  actual PodCIDRs are discovered through Kubernetes. Shared router
  instance/template configuration is managed separately.
- [tf-gitops](./tf-gitops): SOPS key provisioning, a repository-scoped GitHub
  deploy key and Flux bootstrap. Flux owns the platform, TLS and app resources.

Talos boots from a signed Image Factory NoCloud Secure Boot qcow2 image with
the guest-agent extension already installed. UEFI starts with an empty key
store so the signed image can enroll Sidero's keys automatically inside the
VM. Each VM has persistent, separately named Secure Boot NVRAM; do not reset
it on subsequent boots. The installer image is also the Secure Boot variant.
Firmware features are ordered as libvirt returns them (`enrolled-keys` before
`secure-boot`) to avoid a list-order inconsistency in the pinned provider.
A credential-free `cidata` ISO supplies static
networking during maintenance mode. The Talos provider then applies the full
configuration over the node API. The libvirt virtio agent channel is explicitly
present. Talos is managed through its API; no shell, SSH or package manager is used.
The three machine configurations disable Flannel and kube-proxy before
bootstrap, enable workload scheduling, and configure the same API VIP.
Scheduling is enabled by removing the control-plane taint in `KubeNodeConfig`,
not by mixing the legacy `cluster.allowSchedulingOnControlPlanes` field with
Talos 1.14 documents. Static `HostnameConfig` documents explicitly set
`auto: off` to override the generated automatic-hostname default.

## Prerequisites

- Linux host with KVM/libvirt, QEMU, UEFI/OVMF firmware, an existing writable
  libvirt pool (`default`) and existing bridge (`br0`).
- Terraform >=1.9, compatible `kubectl` (1.36.x) and `talosctl` (1.14.x).
  Deployment also uses Git, jq, SOPS, OpenSSL, curl and dig.
  Helm and Flux CLIs are useful for diagnostics but not required by `deploy.sh`.
- Host capacity for 12 vCPUs, 18 GiB RAM and three 100 GiB virtual
  disks plus the base image.
- Reserve/exclude `.30` through `.32` and `.253` from DHCP and verify no other devices
  use them. The configured MACs must also be unused.
- The Terraform runner must reach each node's TCP 50000 and API TCP 6443,
  including the VIP. Node-to-node traffic must permit Talos discovery, etcd,
  Kubernetes and Cilium VXLAN (UDP 8472). Keep node management ports on the
  trusted LAN; do not expose the Talos API publicly.
- The host bridge must have connectivity to `192.168.89.0/24`. An address only
  on `192.168.88.0/24` is insufficient without routing. The host currently uses
  `192.168.89.254`; do not assign that address to the cluster VIP.
- Internet access to Terraform Registry, Talos Image Factory, container
  registries and the Cilium chart repository.
- An initialized GitHub repository containing the committed setup on `main`,
  with local `main` matching `origin/main`. The GitHub token needs repository
  contents and deploy-key administration permissions. Terraform creates a
  repository-scoped SSH key; the GitHub token is not stored in the cluster.
- A local age key matching `.sops.yaml`, and the DNS-controller and Grafana
  Secrets encrypted for that key. The DNS-controller Secret must contain
  credentials and the public CA for this router.
- Prepared router HTTPS/API-SSL services and shared BGP instance/template;
  see [router prerequisites](./tf-mikrotik/README.md). Management-service setup,
  host preparation and installing the public application CA in client trust
  stores remain external steps.

The cluster and Cilium roots do not change host networking, router configuration
or DHCP. Router peer changes require a separate `tf-mikrotik` apply.
Review permissions on the libvirt pool before applying.

## Validate without deploying

From this repository root:

```bash
terraform -chdir=tf-k8s-cluster init -backend=false
terraform -chdir=tf-k8s-cluster fmt -check
terraform -chdir=tf-k8s-cluster validate
terraform -chdir=tf-k8s-cluster test
terraform -chdir=tf-cilium init -backend=false
terraform -chdir=tf-cilium fmt -check
terraform -chdir=tf-cilium validate
terraform -chdir=tf-cilium test
terraform -chdir=tf-mikrotik init -backend=false
terraform -chdir=tf-mikrotik validate
terraform -chdir=tf-mikrotik test
terraform -chdir=tf-gitops init -backend=false
terraform -chdir=tf-gitops validate
terraform -chdir=tf-gitops test
python3 -m unittest discover -s tests -v
```

Tests mock hypervisor and remote Talos/Helm/Kubernetes/GitHub/Flux operations.
The deployment tests run against stub commands, not the live cluster.
Cluster tests generate real
Talos secrets/configurations locally in isolated test state and never create
VMs, bootstrap a real cluster, write access configs or install Cilium.

## Deploy

Configure the ignored variables files once; do not overwrite configured files:

```bash
umask 077
test -e tf-k8s-cluster/terraform.tfvars ||
  cp tf-k8s-cluster/terraform.tfvars.example tf-k8s-cluster/terraform.tfvars
test -e tf-mikrotik/terraform.tfvars ||
  cp tf-mikrotik/terraform.tfvars.example tf-mikrotik/terraform.tfvars
test -e tf-gitops/terraform.tfvars ||
  cp tf-gitops/terraform.tfvars.example tf-gitops/terraform.tfvars
# Review addressing, resources and host settings before proceeding.
export GITHUB_TOKEN="$(gh auth token)"
./deploy.sh
```

[deploy.sh](./deploy.sh) checks published Git state and SOPS decryption, then:

1. Applies the Talos infrastructure and waits for authenticated API readiness.
2. Installs Cilium, enabling Gateway API only if its CRDs already exist.
3. Applies enabled router peers with the actual Kubernetes-assigned PodCIDRs.
4. Provisions the SOPS key and bootstraps Flux through Terraform.
5. Waits for Gateway API CRDs; enables Cilium Gateway API if needed.
6. Waits for platform, BGP, TLS and apps in dependency order.
7. Exports a uniquely named public CA certificate and checks seven DNS records
   and four HTTPS Gateway endpoints.

Each apply displays its plan and applies changes automatically using
`-auto-approve`, without asking for confirmation. Review configuration before
running the script. It stops on the first failure and can
be run from any working directory. After resolving a failure, rerun it to
reconcile the stages. Each Terraform root retains separate state; dependencies
are sequenced outside Terraform to avoid first-plan provider initialization
against a cluster that does not exist yet. Bootstrap commits generated Flux
files; the script fast-forwards local Git afterward without rewriting user work.
Before starting Cilium, the script uses `kubectl` and the generated kubeconfig
to wait up to five minutes for the API VIP's authenticated `/readyz` check.
Failed checks are reported and retried; a timeout stops deployment without
starting the Cilium stage. It waits for Node Ready only after Cilium is installed.

The checked-in Flux dependencies activate all layers automatically; no manual
suspend-flag edits are required. The script refuses to take over an existing
Flux namespace absent from the bootstrap root's state. See
[bootstrap ownership](./tf-gitops/README.md) before adopting an existing setup.
Do not delete Terraform state to force a fresh deployment.
After an explicitly approved clean teardown, retained kubeconfigs are not used
to query the deleted cluster when infrastructure state has no managed VMs.
Terraform recreates the credentials before API and Flux ownership checks.

NoCloud seed volumes leave their format unspecified because libvirt detects
the uploaded content as ISO. Pinning them to `raw` causes a provider
inconsistent-result error after upload. If an apply fails partway through,
retain the existing state and disks; review the next plan before approving
any replacements.

### Verify the cluster

After deployment, verify Secure Boot using the generated Talos configuration:

```bash
export TALOSCONFIG="$PWD/tf-k8s-cluster/artifacts/talosconfig"
talosctl -n 192.168.89.30 get securitystate
talosctl -n 192.168.89.31 get securitystate
talosctl -n 192.168.89.32 get securitystate
```

Each node must report Secure Boot enabled. If troubleshooting a node still in
maintenance mode before configuration is applied, add `--insecure` instead.

Until Cilium is installed, nodes/CoreDNS are expected to be NotReady/Pending.
Stage one intentionally does not wait for Kubernetes readiness, avoiding a
CNI bootstrap deadlock. Bootstrap runs once through a stateful Talos resource.
Never rerun `talosctl bootstrap` on a functioning cluster or delete the state.

Configs are written only under
[tf-k8s-cluster/artifacts](./tf-k8s-cluster/artifacts), with directory mode
0700 and file mode 0600. Neither `~/.kube/config` nor `~/.talos/config` is
modified. If changing `cluster_name`, set it identically in both Terraform roots.

```bash
export TALOSCONFIG="$PWD/tf-k8s-cluster/artifacts/talosconfig"
export KUBECONFIG="$PWD/tf-k8s-cluster/artifacts/kubeconfig"
kubectl config current-context
kubectl cluster-info
kubectl wait --for=condition=Ready nodes --all --timeout=10m
kubectl get nodes -o wide
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints
kubectl -n kube-system rollout status daemonset/cilium --timeout=10m
kubectl -n kube-system rollout status deployment/cilium-operator --timeout=10m
kubectl -n kube-system rollout status deployment/coredns --timeout=10m
talosctl health
talosctl -n 192.168.89.30,192.168.89.31,192.168.89.32 get extensions
virsh -c qemu:///system qemu-agent-command talos-cp-01 '{"execute":"guest-ping"}'
```

Repeat guest-ping on the other two domains. Use **direct node IPs** for
`talosctl`, never the Kubernetes VIP. Verify all three nodes are control planes,
Ready, and have no control-plane `NoSchedule` taint. With Cilium CLI installed,
run `cilium status --wait` and `cilium connectivity test
--namespace-labels pod-security.kubernetes.io/enforce=privileged` to verify
cross-node networking, DNS, services and policies. Connectivity tests create
temporary test workloads; they are not part of provisioning.

## Operations and maintenance

- `deploy.sh` coordinates Terraform, router peers and Flux bootstrap. Individual
  Terraform roots can still be planned/applied separately; follow
  [the GitOps dependency order](./gitops/README.md).
- The entrypoint explicitly selects Cilium's `enable_gateway_api` value on each
  apply. For standalone Cilium applies on a configured cluster, persist
  `enable_gateway_api = true` in its ignored variables file or pass
  `-var=enable_gateway_api=true` to avoid disabling Gateway API.
- Local-path storage uses the Talos-managed directory `/var/mnt/local-path`
  on the existing EPHEMERAL filesystem; it does not allocate/format another
  partition. It remains node-local, not replicated or a backup.
- Pod CIDRs use `10.244.0.0/16`, service CIDRs use `10.96.0.0/12`, and
  LoadBalancer addresses use `172.16.0.0/16`. Avoid overlapping allocations
  in connected networks.
- Terraform state contains **private keys and cluster-admin credentials**.
  `sensitive` hides display; it does not encrypt state. Protect all states,
  backups, saved plans and generated configs; use an encrypted, access-controlled
  backend before long-term use. Lock files should be committed.
- VM domains, system/base disks and Talos secrets have `prevent_destroy`
  guards. Changing the base image version is not an OS upgrade and can propose
  blocked disk replacement. Do not remove guards to perform upgrades.
- The Talos apply resource uses `no_reboot`. Talos 1.14 no longer detects or
  automatically reboots for reboot-requiring configuration changes: an apply
  can succeed while such changes still need a separately scheduled reboot.
  Config reconciliation also runs concurrently across nodes, so do not use it
  for disruptive cluster-wide changes. This is initial provisioning, not a
  rolling maintenance engine. Plan upgrades one node at a time with backups
  using `talosctl upgrade` / `talosctl upgrade-k8s`. Use the Image Factory
  installer output to preserve the guest-agent extension, not a vanilla image.
  Changing the Kubernetes version input alone is not a supported upgrade.
- Teardown is destructive and never automatic: back up applications and etcd,
  explicitly approve it, destroy the Cilium stage first, then deliberately
  remove the infrastructure protection guards before destroying that stage.
  Preserve unrelated VM domains, disks and Terraform states on the shared host.

## Inspiration and references

The three-node scheduling/VIP approach is informed by
[prateekjaindev/homelab](https://github.com/prateekjaindev/homelab) and its
[Talos blog post](https://blog.prateekjain.dev/building-a-3-node-highly-available-kubernetes-homelab-with-talos-linux-0372066fe49c).

- [Talos NoCloud networking](https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/cloud-platforms/nocloud)
- [Talos Secure Boot](https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/bare-metal-platforms/secureboot)
- [Talos Cilium requirements](https://docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium)
- [Talos Image Factory](https://factory.talos.dev/)
- [Cilium Kubernetes compatibility](https://docs.cilium.io/en/v1.20/network/kubernetes/compatibility/)
