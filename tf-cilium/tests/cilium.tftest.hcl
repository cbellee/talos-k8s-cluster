mock_provider "helm" {}

variables {
  enable_gateway_api = false
}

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
      yamldecode(helm_release.cilium.values[0]).envoy.extraHostPathMounts == [{
        name             = "talos-bpf"
        mountPath        = "/sys/fs/bpf"
        hostPath         = "/sys/fs/bpf"
        hostPathType     = "Directory"
        readOnly         = true
        mountPropagation = "HostToContainer"
      }] &&
      !contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.ciliumAgent, "SYS_MODULE") &&
      !contains(yamldecode(helm_release.cilium.values[0]).securityContext.capabilities.cleanCiliumState, "SYS_MODULE") &&
      yamldecode(helm_release.cilium.values[0]).operator.replicas == 2 &&
      !yamldecode(helm_release.cilium.values[0]).gatewayAPI.enabled &&
      !yamldecode(helm_release.cilium.values[1]).gatewayAPI.enabled
    )
    error_message = "Cilium must use Talos mounts/capabilities and KubePrism, and not require undeployed Gateway API CRDs."
  }

}

run "gateway_api_after_crds" {
  command = plan
  variables {
    enable_gateway_api = true
  }
  assert {
    condition     = yamldecode(helm_release.cilium.values[1]).gatewayAPI.enabled
    error_message = "Gateway API must be enabled only through the explicit post-CRD opt-in."
  }
}
