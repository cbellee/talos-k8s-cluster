locals {
  node_ips     = [for node in var.control_planes : node.ip]
  primary_ip   = local.node_ips[0]
  api_endpoint = "https://${var.api_vip}:6443"
  node_subnet  = cidrsubnet("${local.primary_ip}/${var.netmask_prefix}", 0, 0)
}

resource "terraform_data" "topology" {
  lifecycle {
    precondition {
      condition = (
        !contains(local.node_ips, var.api_vip) &&
        !contains(local.node_ips, var.gateway_ip) &&
        var.api_vip != var.gateway_ip
      )
      error_message = "The API VIP, gateway and node addresses must not collide."
    }

    precondition {
      condition = alltrue([for ip in concat(local.node_ips, [var.api_vip, var.gateway_ip]) :
        cidrsubnet("${ip}/${var.netmask_prefix}", 0, 0) == local.node_subnet &&
        ip != cidrhost(local.node_subnet, 0) &&
        ip != cidrhost(local.node_subnet, -1)
      ])
      error_message = "All nodes, the gateway and API VIP must be usable addresses in the same subnet."
    }

    precondition {
      condition = alltrue([
        for pair in [
          [local.node_subnet, var.pod_network_cidr],
          [local.node_subnet, var.service_cidr],
          [var.pod_network_cidr, var.service_cidr],
        ] :
        cidrhost("${cidrhost(pair[0], 0)}/${min(tonumber(split("/", pair[0])[1]), tonumber(split("/", pair[1])[1]))}", 0) !=
        cidrhost("${cidrhost(pair[1], 0)}/${min(tonumber(split("/", pair[0])[1]), tonumber(split("/", pair[1])[1]))}", 0)
      ])
      error_message = "Node, pod and service CIDRs must not overlap."
    }
  }
}

resource "talos_image_factory_schematic" "qemu" {
  schematic = yamlencode({
    customization = {
      systemExtensions = {
        officialExtensions = ["siderolabs/qemu-guest-agent"]
      }
    }
  })
}

data "talos_image_factory_urls" "qemu" {
  talos_version     = var.talos_version
  schematic_id      = talos_image_factory_schematic.qemu.id
  platform          = "nocloud"
  architecture      = "amd64"
  disk_image_format = "qcow2"
}

removed {
  from = libvirt_volume.base_image

  lifecycle {
    destroy = false
  }
}

removed {
  from = libvirt_volume.node_disk

  lifecycle {
    destroy = false
  }
}

resource "libvirt_volume" "secureboot_base_image" {
  name = "${var.cluster_name}-${trimprefix(var.talos_version, "v")}-secureboot-base.qcow2"
  pool = var.storage_pool
  type = "file"
  target = {
    format = { type = "qcow2" }
  }
  create = {
    content = { url = data.talos_image_factory_urls.qemu.urls.disk_image_secureboot }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "libvirt_volume" "secureboot_node_disk" {
  for_each      = var.control_planes
  name          = "${each.key}-secureboot.qcow2"
  pool          = var.storage_pool
  type          = "file"
  capacity      = var.disk_size_bytes
  capacity_unit = "bytes"
  target = {
    format = { type = "qcow2" }
  }
  backing_store = {
    path   = libvirt_volume.secureboot_base_image.path
    format = { type = "qcow2" }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "libvirt_cloudinit_disk" "network" {
  for_each = var.control_planes
  name     = "${each.key}-network.iso"
  # Talos explicitly ignores cloud-config user-data, entering maintenance mode.
  # The seed supplies static networking only; the Talos provider owns machine config.
  user_data = "#cloud-config\n"
  meta_data = yamlencode({
    instance-id    = each.key
    local-hostname = each.key
  })
  network_config = yamlencode({
    version = 2
    ethernets = {
      eth0 = {
        match       = { macaddress = each.value.mac }
        set-name    = "eth0"
        dhcp4       = false
        addresses   = ["${each.value.ip}/${var.netmask_prefix}"]
        gateway4    = var.gateway_ip
        nameservers = { addresses = var.dns_servers }
      }
    }
  })
}

resource "libvirt_volume" "network_seed" {
  for_each = var.control_planes
  name     = "${each.key}-network.iso"
  pool     = var.storage_pool
  type     = "file"
  # Libvirt detects ISO after upload; do not pin the initial raw format.
  target = {}
  create = {
    content = { url = libvirt_cloudinit_disk.network[each.key].path }
  }
}

resource "libvirt_domain" "node" {
  for_each    = var.control_planes
  depends_on  = [terraform_data.topology]
  name        = each.key
  type        = "kvm"
  memory      = each.value.memory
  memory_unit = "MiB"
  vcpu        = each.value.vcpu
  autostart   = var.autostart
  running     = true

  cpu      = { mode = "host-passthrough" }
  features = { acpi = true }
  os = {
    firmware = "efi"
    firmware_info = {
      # Match libvirt's read-back order; the provider models this as a list.
      features = [
        { name = "enrolled-keys", enabled = "no" },
        { name = "secure-boot", enabled = "yes" },
      ]
    }
    nv_ram = {
      nv_ram = "/var/lib/libvirt/qemu/nvram/${each.key}-secureboot_VARS.fd"
    }
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
    boot_devices = [{ dev = "hd" }]
  }
  devices = {
    disks = [
      {
        device = "disk"
        driver = { name = "qemu", type = "qcow2" }
        source = {
          volume = { pool = var.storage_pool, volume = libvirt_volume.secureboot_node_disk[each.key].name }
        }
        target = { bus = "virtio", dev = "vda" }
      },
      {
        device = "cdrom"
        source = {
          volume = { pool = var.storage_pool, volume = libvirt_volume.network_seed[each.key].name }
        }
        target   = { bus = "sata", dev = "sda" }
        readonly = true
      },
    ]
    interfaces = [{
      model  = { type = "virtio" }
      mac    = { address = each.value.mac }
      source = { bridge = { bridge = var.bridge } }
    }]
    channels = [{
      source = { unix = { mode = "bind" } }
      target = { virt_io = { name = "org.qemu.guest_agent.0" } }
    }]
    consoles = [{
      target = { type = "serial", port = 0 }
    }]
  }

  lifecycle {
    prevent_destroy = true
  }
}
