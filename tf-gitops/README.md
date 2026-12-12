# Terraform Flux bootstrap

This root runs after Talos, Cilium and the router peers. It manages:

- The protected `flux-system` namespace and `sops-age` Secret.
- A protected ECDSA SSH key and repository-scoped GitHub deploy key.
- Flux v2.9.1 bootstrap through the pinned Flux Terraform provider.

Flux owns the platform, TLS and app manifests. Their checked-in dependencies
activate them automatically after Gateway API readiness. Gateway API CRDs remain
Flux-owned; Cilium remains Helm/Terraform-owned.

## Inputs and credentials

Use the existing, initialized GitHub repository containing the published setup.
The default owner/repository are `cbellee/talos-k8s-cluster`; the branch is
`main`. The entrypoint and GitOps manifests target `talos-k8s-cluster`.

Configure `sops_age_key_path` in the ignored `terraform.tfvars` if the private
key is not at `~/.config/sops/age/keys.txt`. It must match `.sops.yaml` and decrypt
the encrypted Grafana and router DNS-controller Secrets.

Provide `GITHUB_TOKEN` in the environment with repository contents and deploy-key
administration permissions. The GitHub provider uses it to register the deploy
key. Bootstrap uses the SSH key to push generated manifests, so the deploy key
has repository-scoped write access. Flux uses the same SSH key; the token is
not stored in its Kubernetes Secret.

State contains both the age private key and SSH private key. Use encrypted,
access-controlled state storage and protect saved plans/backups. `sensitive`
does not encrypt state. Do not expose Terraform debug logs or Secret contents.

## Deployment

Prefer [deploy.sh](../deploy.sh), which verifies credentials and dependency order,
applies this root and waits for the complete setup. It requires a clean checkout
matching `origin/main`. Bootstrap may commit updated generated Flux files; the
entrypoint fetches and fast-forwards local Git afterward.

For a standalone bootstrap, first ensure Cilium is running, router peers are
configured and the published manifests contain the GatewayClass readiness gate:

```bash
export GITHUB_TOKEN="$(gh auth token)"
terraform -chdir=tf-gitops init
terraform -chdir=tf-gitops plan
terraform -chdir=tf-gitops apply
```

Complete the Gateway API enablement and readiness sequence in
[the GitOps guide](../gitops/README.md) when running roots individually.
Bootstrap alone does not make the entire setup ready. The compatibility helper
`gitops/scripts/bootstrap_flux.sh` delegates to the full deployment entrypoint.

## Existing installations and recovery

This root is safe to rerun when its state is retained. A partial apply can have
created namespace/Secret/key resources before Flux finishes; retain that state
and resolve the reported error before rerunning.

An independently bootstrapped running cluster is not automatically adopted.
The entrypoint refuses an existing Flux namespace not managed by this root.
Adoption needs a separately reviewed plan: import the namespace and SOPS Secret,
register the Terraform-managed deploy key, import the Flux bootstrap resource,
then review authentication and generated-manifest differences before applying.
Do not blindly run an apply, repeat cluster bootstrap, delete state or replace
the running cluster to bypass this check.

All resources have `prevent_destroy`; bootstrap also retains the namespace and
Git manifests on deletion. Teardown requires explicit review and removal of
protection guards. Destroying Flux can stop reconciliation for the whole cluster.

## Offline validation

```bash
terraform -chdir=tf-gitops init -backend=false
terraform -chdir=tf-gitops fmt -check
terraform -chdir=tf-gitops validate
terraform -chdir=tf-gitops test
(cd tests/flux-health && go test ./...)
```

Tests use mocked providers and a non-secret fixture, not the local age key or
the running cluster. The Go test parses and evaluates the checked-in GatewayClass
health expressions using the running kustomize-controller's Flux runtime version.
Missing top-level status is a retried health-check error; only an Accepted=True
condition for the current generation releases the platform readiness gate.
