mock_provider "flux" {}
mock_provider "github" {}
mock_provider "kubernetes" {}
mock_provider "tls" {}

variables {
  sops_age_key_path = "tests/fixtures/age-key.txt"
}

run "gateway_readiness_gates_platform" {
  command = plan

  assert {
    condition = (
      contains(
        [for dependency in yamldecode(file("../gitops/clusters/${var.cluster_name}/infrastructure.yaml")).spec.dependsOn : dependency.name],
        "gateway-api-crds"
      ) &&
      !try(yamldecode(file("../gitops/clusters/${var.cluster_name}/gateway-api.yaml")).spec.wait, false) &&
      yamldecode(file("../gitops/clusters/${var.cluster_name}/gateway-api.yaml")).spec.healthChecks[0].name == "cilium" &&
      length(yamldecode(file("../gitops/clusters/${var.cluster_name}/gateway-api.yaml")).spec.healthCheckExprs) == 1
    )
    error_message = "Platform must wait for the accepted Cilium GatewayClass; wait=true would ignore the explicit GatewayClass health check."
  }
}

run "bootstrap_with_protected_credentials" {
  command = plan

  assert {
    condition = (
      kubernetes_secret_v1.sops_age.metadata[0].name == "sops-age" &&
      kubernetes_secret_v1.sops_age.metadata[0].namespace == "flux-system" &&
      nonsensitive(kubernetes_secret_v1.sops_age.data["age.agekey"]) == file(var.sops_age_key_path) &&
      github_repository_deploy_key.flux.repository == var.github_repository &&
      !github_repository_deploy_key.flux.read_only &&
      flux_bootstrap_git.cluster.path == "gitops/clusters/talos-k8s-cluster" &&
      flux_bootstrap_git.cluster.version == "v2.9.1" &&
      flux_bootstrap_git.cluster.keep_namespace &&
      !flux_bootstrap_git.cluster.delete_git_manifests
    )
    error_message = "Bootstrap must provision SOPS, use a repository-scoped deploy key, pin Flux and retain Git manifests and namespace."
  }
}
