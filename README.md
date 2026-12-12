# Talos Kubernetes cluster

Terraform/libvirt sibling of `../k8s-cluster`, replacing Ubuntu, cloud-init
provisioning, SSH, Ansible and kubeadm with Talos Linux. This is a new cluster,
not an in-place OS conversion. Terraform provisions Talos and Cilium.
[GitOps migration](./gitops/README.md) includes the staged platform/application
port and a separate [peers-only router stack](./tf-mikrotik/README.md).

No source Terraform state, plaintext credentials, private keys, environment
files, generated output, Git history, or existing VM disks are copied.
The original SOPS-encrypted application Secrets are retained as ciphertext.
The Ubuntu cluster is untouched.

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
  at `localhost:7445`, two operators, Hubble and BGP capability.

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
present. This is not an Ubuntu cloud-init image; no shell, SSH or apt is used.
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
  Helm CLI is only needed for local chart rendering checks.
- Host capacity for 12 additional vCPUs, 18 GiB RAM and three 100 GiB virtual
  disks plus the base image, alongside the existing Ubuntu cluster.
- Reserve/exclude `.30` through `.32` and `.253` from DHCP and verify no other devices
  use them. The proposed MACs must also be unused.
- The Terraform runner must reach each node's TCP 50000 and API TCP 6443,
  including the VIP. Node-to-node traffic must permit Talos discovery, etcd,
  Kubernetes and Cilium VXLAN (UDP 8472). Keep node management ports on the
  trusted LAN; do not expose the Talos API publicly.
- The host bridge must have connectivity to `192.168.89.0/24`. An address only
  on `192.168.88.0/24` is insufficient without routing. The host currently uses
  `192.168.89.254`; do not assign that address to the cluster VIP.
- Internet access to Terraform Registry, Talos Image Factory, container
  registries and the Cilium chart repository.

Terraform does not change host networking, router configuration or DHCP.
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
```

Tests mock hypervisor and remote Talos/Helm operations. They generate real
Talos secrets/configurations locally in isolated test state and never create
VMs, bootstrap a real cluster, write access configs or install Cilium.

## Deploy only after explicit approval

```bash
umask 077
cp tf-k8s-cluster/terraform.tfvars.example tf-k8s-cluster/terraform.tfvars
# Review addressing, resources and host settings before proceeding.
./deploy.sh
```

[deploy.sh](./deploy.sh) initializes and applies the cluster first, then Cilium.
Each apply displays its plan and requests approval when changes are needed;
the script does not use `-auto-approve`. It stops on the first failure and can
be run from any working directory. After resolving a failure, rerun it to
reconcile both stages. The two Terraform states remain separate.
Before starting Cilium, the script uses `kubectl` and the generated kubeconfig
to wait up to five minutes for the API VIP's authenticated `/readyz` check.
Failed checks are reported and retried; a timeout stops deployment without
starting the Cilium stage. It does not wait for Node Ready, which requires CNI.

NoCloud seed volumes leave their format unspecified because libvirt detects
the uploaded content as ISO. Pinning them to `raw` causes a provider
inconsistent-result error after upload. If an apply fails partway through,
retain the existing state and disks; review the next plan before approving
any replacements.

### Recovering the initial non-Secure-Boot deployment

This migration is only for the initial failed deployment, before bootstrap.
It is not a conversion procedure for an existing cluster.

The `removed` blocks forget the original base and node volumes without deleting
their files. New volumes use `-secureboot` names. Existing VM definitions are
updated to attach those fresh disks and use fresh `-secureboot_VARS.fd` NVRAM
files; the previous disk and NVRAM files remain on the host. Retained volumes
are no longer managed by Terraform and must not be deleted while needed.

Review the cluster plan before applying: expect four old volumes to be
forgotten, four signed-image volumes to be created, and three VM definitions
to be updated in place. The libvirt provider stops and restarts the VMs for
these updates. No existing system disks or VM domains should be destroyed.
Do not remove the `removed` blocks until every affected state has migrated.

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

## Isolation, maintenance and staged migration

- Infrastructure deployment does not bootstrap Flux or apply router changes.
  Follow [the GitOps cutover procedure](./gitops/README.md). Platform, TLS and
  application reconciliation start suspended; the old pool is reused only
  after stopping old-cluster advertisements.
- Gateway API stays disabled until Flux installs the pinned CRDs and
  `enable_gateway_api` is explicitly set in the Cilium Terraform root.
- Local-path storage uses the Talos-managed directory `/var/mnt/local-path`
  on the existing EPHEMERAL filesystem; it does not allocate/format another
  partition. It remains node-local, not replicated or a backup. Existing
  Ubuntu volumes and application data are not migrated.
- Pod/service CIDRs match the original defaults but are local to each cluster.
  Reallocate them before adding pod routing or multi-cluster connectivity.
- Terraform state contains **private keys and cluster-admin credentials**.
  `sensitive` hides display; it does not encrypt state. Protect both states,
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
  Do not point this project at the Ubuntu Terraform state or import its VMs.

## Inspiration and references

This adapts the existing local Terraform/libvirt structure, informed by the
three-node scheduling/VIP approach in
[prateekjaindev/homelab](https://github.com/prateekjaindev/homelab) and its
[Talos blog post](https://blog.prateekjain.dev/building-a-3-node-highly-available-kubernetes-homelab-with-talos-linux-0372066fe49c).
It does not copy that repository's manifests.

- [Talos NoCloud networking](https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/cloud-platforms/nocloud)
- [Talos Secure Boot](https://docs.siderolabs.com/talos/v1.14/platform-specific-installations/bare-metal-platforms/secureboot)
- [Talos Cilium requirements](https://docs.siderolabs.com/kubernetes-guides/cni/deploying-cilium)
- [Talos Image Factory](https://factory.talos.dev/)
- [Cilium Kubernetes compatibility](https://docs.cilium.io/en/v1.20/network/kubernetes/compatibility/)
