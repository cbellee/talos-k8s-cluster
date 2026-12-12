mock_provider "helm" {}

run "talos_compatible_cilium" {
  command = plan

  assert {
    condition = (
      helm_release.cilium.namespace == "kube-system" &&
      helm_release.cilium.wait &&
      yamldecode(helm_release.cilium.values[0]).kubeProxyReplacement &&
      yamldecode(helm_release.cilium.values[0]).ipam.mode == "kubernetes" &&
      yamldecode(helm_release.cilium.values[0]).k8sServiceHost == "localhost" &&
      yamldecode(helm_release.cilium.values[0]).k8sServicePort == 7445 &&
      !yamldecode(helm_release.cilium.values[0]).cgroup.autoMount.enabled &&
      yamldecode(helm_release.cilium.values[0]).cgroup.hostRoot == "/sys/fs/cgroup" &&
      !yamldecode(helm_release.cilium.values[0]).bpf.autoMount.enabled &&
      !contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.ciliumAgent, "SYS_MODULE") &&
      !contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.cleanCiliumState, "SYS_MODULE") &&
      yamldecode(helm_release.cilium.values[0]).operator.replicas == 2 &&
      !yamldecode(helm_release.cilium.values[0]).gatewayAPI.enabled
    )
    error_message = "Cilium must use Talos mounts/capabilities and KubePrism, and not require undeployed Gateway API CRDs."
  }
}
