mock_provider "libvirt" {}
mock_provider "local" {}

override_resource {
  target = talos_image_factory_schematic.qemu
  values = { id = "test-qemu-schematic" }
}

override_data {
  target = data.talos_image_factory_urls.qemu
  values = {
    urls = {
      disk_image            = "https://factory.talos.dev/image/test-qemu-schematic/v1.14.8/nocloud-amd64.qcow2"
      installer             = "factory.talos.dev/nocloud-installer/test-qemu-schematic:v1.14.8"
      disk_image_secureboot = "https://factory.talos.dev/image/test-qemu-schematic/v1.14.8/nocloud-amd64-secureboot.qcow2"
      installer_secureboot  = "factory.talos.dev/nocloud-installer-secureboot/test-qemu-schematic:v1.14.8"
    }
  }
}

override_resource {
  target = talos_machine_configuration_apply.node
}

override_resource {
  target = talos_machine_bootstrap.cluster
}

override_resource {
  target = talos_cluster_kubeconfig.cluster
  values = { kubeconfig_raw = "mock-kubeconfig-no-credentials" }
}

run "three_schedulable_control_planes" {
  command = apply

  assert {
    condition = (
      length(libvirt_domain.node) == 3 &&
      toset(keys(libvirt_domain.node)) == toset(["talos-cp-01", "talos-cp-02", "talos-cp-03"]) &&
      toset(values(output.control_plane_ips)) == toset(["192.168.89.30", "192.168.89.31", "192.168.89.32"]) &&
      output.api_endpoint == "https://192.168.89.253:6443" &&
      alltrue([for node in data.talos_machine_configuration.node :
        yamldecode(split("\n---\n", node.machine_configuration)[0]).machine.type == "controlplane" &&
        !can(yamldecode(split("\n---\n", node.machine_configuration)[0]).cluster.allowSchedulingOnControlPlanes) &&
        !contains(keys(try(one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
          if try(yamldecode(doc).kind, "") == "KubeNodeConfig"
        ]).taints, {})), "node-role.kubernetes.io/control-plane")
      ])
    )
    error_message = "Create exactly three new control planes, all permitted to run workloads, with the reserved VIP."
  }

  assert {
    condition = alltrue([for name, node in data.talos_machine_configuration.node :
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "HostnameConfig"
      ]).hostname == name &&
      try(one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "HostnameConfig"
      ]).auto, "off") == "off"
    ])
    error_message = "Static node hostnames must not conflict with automatic hostname generation."
  }

  assert {
    condition = (alltrue([for name, node in libvirt_domain.node :
      node.running &&
      node.devices.channels[0].target.virt_io.name == "org.qemu.guest_agent.0" &&
      node.devices.channels[0].source.unix.mode == "bind" &&
      node.devices.interfaces[0].mac.address == var.control_planes[name].mac &&
      node.devices.interfaces[0].source.bridge.bridge == "br0" &&
      node.devices.disks[0].target.dev == "vda" &&
      node.devices.disks[1].source.volume.volume == libvirt_volume.network_seed[name].name
      ]) &&
      contains(yamldecode(talos_image_factory_schematic.qemu.schematic).customization.systemExtensions.officialExtensions, "siderolabs/qemu-guest-agent")
    )
    error_message = "VMs need bootable virtio disks, uploaded networking seeds, unique MACs, and both guest-agent extension and channel."
  }

  assert {
    condition = (
      libvirt_volume.secureboot_base_image.create.content.url == data.talos_image_factory_urls.qemu.urls.disk_image_secureboot &&
      output.installer_image == data.talos_image_factory_urls.qemu.urls.installer_secureboot &&
      alltrue([for name, node in libvirt_domain.node :
        node.devices.disks[0].source.volume.volume == libvirt_volume.secureboot_node_disk[name].name &&
        libvirt_volume.secureboot_node_disk[name].backing_store.path == libvirt_volume.secureboot_base_image.path &&
        node.os.nv_ram.nv_ram == "/var/lib/libvirt/qemu/nvram/${name}-secureboot_VARS.fd" &&
        { for feature in node.os.firmware_info.features : feature.name => feature.enabled } == {
          secure-boot   = "yes"
          enrolled-keys = "no"
        } &&
        one([for doc in split("\n---\n", data.talos_machine_configuration.node[name].machine_configuration) : yamldecode(doc)
          if try(yamldecode(doc).kind, "") == "UnattendedInstallConfig"
        ]).installer.image == output.installer_image
      ])
    )
    error_message = "Boot disks and installers must use signed images, with fresh persistent NVRAM for Sidero key enrollment."
  }

  assert {
    condition = alltrue([for name, seed in libvirt_cloudinit_disk.network :
      seed.user_data == "#cloud-config\n" &&
      yamldecode(seed.network_config).ethernets.eth0.addresses == ["${var.control_planes[name].ip}/24"] &&
      yamldecode(seed.network_config).ethernets.eth0.dhcp4 == false &&
      yamldecode(seed.network_config).ethernets.eth0.gateway4 == "192.168.89.1" &&
      yamldecode(seed.meta_data).local-hostname == name
    ])
    error_message = "Maintenance-mode static networking must not depend on DHCP or include credentials."
  }

  assert {
    condition = alltrue([for node in data.talos_machine_configuration.node :
      !strcontains(node.machine_configuration, "kind: KubeFlannelCNIConfig") &&
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "KubeProxyConfig"
      ]).enabled == false &&
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "KubePrismConfig"
      ]).port == 7445 &&
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "Layer2VIPConfig"
      ]).name == var.api_vip &&
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "KubeNetworkConfig"
      ]).podSubnets == [var.pod_network_cidr]
      &&
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "UserVolumeConfig"
      ]).name == "local-path" &&
      one([for doc in split("\n---\n", node.machine_configuration) : yamldecode(doc)
        if try(yamldecode(doc).kind, "") == "UserVolumeConfig"
      ]).volumeType == "directory"
    ])
    error_message = "Real Talos configuration must disable Flannel/kube-proxy and configure KubePrism, VIP and consistent pod IPAM."
  }

  assert {
    condition = (
      talos_machine_bootstrap.cluster.node == "192.168.89.30" &&
      alltrue([for node in talos_machine_configuration_apply.node : node.apply_mode == "no_reboot"]) &&
      local_sensitive_file.kubeconfig.file_permission == "0600" &&
      local_sensitive_file.talosconfig.file_permission == "0600" &&
      endswith(output.kubeconfig_path, "/tf-k8s-cluster/artifacts/kubeconfig")
    )
    error_message = "Bootstrap one node only, avoid automatic reboots, and keep private configs scoped to this project."
  }
}

run "reject_two_control_planes" {
  command = plan
  variables {
    control_planes = {
      talos-cp-01 = { ip = "192.168.89.30", mac = "52:54:00:89:30:01", vcpu = 4, memory = 6144 }
      talos-cp-02 = { ip = "192.168.89.31", mac = "52:54:00:89:30:02", vcpu = 4, memory = 6144 }
    }
  }
  expect_failures = [var.control_planes]
}

run "reject_duplicate_node_addresses" {
  command = plan
  variables {
    control_planes = {
      talos-cp-01 = { ip = "192.168.89.30", mac = "52:54:00:89:30:01", vcpu = 4, memory = 6144 }
      talos-cp-02 = { ip = "192.168.89.30", mac = "52:54:00:89:30:02", vcpu = 4, memory = 6144 }
      talos-cp-03 = { ip = "192.168.89.32", mac = "52:54:00:89:30:03", vcpu = 4, memory = 6144 }
    }
  }
  expect_failures = [var.control_planes]
}

run "reject_vip_collision" {
  command = plan
  variables {
    api_vip = "192.168.89.30"
  }
  expect_failures = [terraform_data.topology]
}

run "reject_overlapping_networks" {
  command = plan
  variables {
    pod_network_cidr = "192.168.0.0/16"
  }
  expect_failures = [terraform_data.topology]
}
