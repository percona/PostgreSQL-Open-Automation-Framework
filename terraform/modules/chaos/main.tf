# CHAOS (Percona's internal Proxmox-backed lab) VMs.
#
# Differences from the public-cloud modules, all forced by the chaos_instance
# resource schema:
#   - No instance-type catalogue: CPU and RAM are set directly. The shared
#     `instance_type` field is parsed as "<cpu>c<mem>g" (validated in the root).
#   - No attachable data disk: `storage_gb` sizes the root disk, so PGDATA lives
#     on the root filesystem and data_disk_device is emitted as "" (the Ansible
#     storage role skips the data-disk step when it is empty).
#   - No public/private split: each VM has one IP on the CHAOS subnet, which is
#     emitted as both public_ip and private_ip.
#   - No SSH key injection: CHAOS installs the FreeIPA keys of `ssh_user`.

locals {
  vms_by_name = { for v in var.vms : v.name => v }

  # "4c16g" -> { cpu = 4, mem = 16 }. Format is validated in the cloud root.
  sizes = {
    for v in var.vms : v.name => {
      cpu = tonumber(regex("^([0-9]+)c([0-9]+)g$", v.instance_type)[0])
      mem = tonumber(regex("^([0-9]+)c([0-9]+)g$", v.instance_type)[1])
    }
  }

  instance_names = { for v in var.vms : v.name => "${var.name_prefix}-${v.name}" }
}

resource "chaos_instance" "vm" {
  for_each = local.vms_by_name

  name              = local.instance_names[each.key]
  os                = var.os_image
  cpu_cores         = local.sizes[each.key].cpu
  memory            = local.sizes[each.key].mem
  disk              = each.value.storage_gb
  ssh_user          = var.ssh_user
  description       = "poaf ${var.name_prefix} - ${each.key}"
  delete_after_days = var.delete_after_days

  user_data = <<-CLOUDINIT
    #cloud-config
    preserve_hostname: false
    hostname: ${local.instance_names[each.key]}
    runcmd:
      - hostnamectl set-hostname "${local.instance_names[each.key]}"
      - grep -q " ${local.instance_names[each.key]}$" /etc/hosts || echo "127.0.1.1 ${local.instance_names[each.key]}" >> /etc/hosts
  CLOUDINIT

  # The provider reconciles the full set: anything not listed here is removed
  # from the instance. Every VM gets the whole PG-stack port list from the
  # subnet — the tiers are small and the in-VM firewall role narrows further.
  firewall_rules = toset(concat(
    [
      {
        source   = var.subnet_cidr
        port     = var.cluster_ports
        protocol = "tcp"
        comment  = "poaf cluster traffic from CHAOS subnet"
      },
      # CHAOS allows SSH from the VPN by default but blocks it between VMs.
      # Kept separate from cluster_ports so overriding that list cannot drop it.
      # Sourced from the subnet, not peer IPs: rules are inline on the instance,
      # so referencing the other VMs' addresses would be a dependency cycle.
      {
        source   = var.subnet_cidr
        port     = "22"
        protocol = "tcp"
        comment  = "poaf SSH between VMs from CHAOS subnet"
      },
    ],
    var.extra_firewall_rules,
  ))
}
