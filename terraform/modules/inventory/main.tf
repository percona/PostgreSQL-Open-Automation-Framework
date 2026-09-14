locals {
  ssh_key_expanded = pathexpand(var.ssh_private_key_path)

  # External (already-existing) etcd members have no Terraform-managed facts;
  # they appear in the inventory with their name echoed as ansible_host and no
  # data_disk_* / private_ip / zone / instance_type vars. Operators can override
  # via host_vars / group_vars.
  database_inventory = [
    for n in var.database_hosts : {
      name              = n
      ip                = try(var.vm_facts[n].public_ip, n)
      data_disk_size_gb = try(var.vm_facts[n].data_disk_size_gb, 0)
      data_disk_device  = try(var.vm_facts[n].data_disk_device, "")
      local_nvme_gb     = try(var.vm_facts[n].local_nvme_gb, 0)
      # INI has no list syntax — Ansible's INI parser strips the quotes out of a
      # JSON list and hands back a bare string — so the devices go over as a
      # comma-joined, space-free value. The storage role accepts either form;
      # the YAML inventory (primary) carries a real list.
      local_nvme_devices = join(",", try(var.vm_facts[n].local_nvme_devices, []))
    }
  ]

  etcd_inventory = [
    for n in var.resolved_etcd_hosts : {
      name              = n
      ip                = try(var.vm_facts[n].public_ip, n)
      data_disk_size_gb = try(var.vm_facts[n].data_disk_size_gb, 0)
      data_disk_device  = try(var.vm_facts[n].data_disk_device, "")
      local_nvme_gb     = try(var.vm_facts[n].local_nvme_gb, 0)
      # INI has no list syntax — Ansible's INI parser strips the quotes out of a
      # JSON list and hands back a bare string — so the devices go over as a
      # comma-joined, space-free value. The storage role accepts either form;
      # the YAML inventory (primary) carries a real list.
      local_nvme_devices = join(",", try(var.vm_facts[n].local_nvme_devices, []))
    }
  ]

  # HAProxy + dedicated pgBackRest backup-server tiers. Both are optional (empty
  # lists when unused) and, unlike etcd, are always Terraform-provisioned vms, so
  # vm_facts are always present. Same shape as database_inventory.
  haproxy_inventory = [
    for n in var.haproxy_hosts : {
      name              = n
      ip                = try(var.vm_facts[n].public_ip, n)
      data_disk_size_gb = try(var.vm_facts[n].data_disk_size_gb, 0)
      data_disk_device  = try(var.vm_facts[n].data_disk_device, "")
      local_nvme_gb     = try(var.vm_facts[n].local_nvme_gb, 0)
      # INI has no list syntax — Ansible's INI parser strips the quotes out of a
      # JSON list and hands back a bare string — so the devices go over as a
      # comma-joined, space-free value. The storage role accepts either form;
      # the YAML inventory (primary) carries a real list.
      local_nvme_devices = join(",", try(var.vm_facts[n].local_nvme_devices, []))
    }
  ]

  backup_inventory = [
    for n in var.backup_hosts : {
      name              = n
      ip                = try(var.vm_facts[n].public_ip, n)
      data_disk_size_gb = try(var.vm_facts[n].data_disk_size_gb, 0)
      data_disk_device  = try(var.vm_facts[n].data_disk_device, "")
      local_nvme_gb     = try(var.vm_facts[n].local_nvme_gb, 0)
      # INI has no list syntax — Ansible's INI parser strips the quotes out of a
      # JSON list and hands back a bare string — so the devices go over as a
      # comma-joined, space-free value. The storage role accepts either form;
      # the YAML inventory (primary) carries a real list.
      local_nvme_devices = join(",", try(var.vm_facts[n].local_nvme_devices, []))
    }
  ]

  # YAML inventory: hostvars live at all.hosts.<name>; groups just reference
  # names. Avoids the var-merge gymnastics that come with listing hostvars
  # under each group's hosts: mapping.
  all_hosts = distinct(concat(
    var.database_hosts,
    var.resolved_etcd_hosts,
    var.haproxy_hosts,
    var.backup_hosts,
  ))

  # Terraform-derived hostvars, keyed only by hosts we actually provisioned.
  # Built as its own map rather than inline in a `cond ? {...} : {}` — a
  # conditional forces Terraform to unify the two branches' types, which only
  # works while every attribute is a scalar (it collapses to map(string)).
  # local_nvme_devices is a list, so the conditional form fails to type-check.
  tf_hostvars = {
    for n, f in var.vm_facts : n => {
      private_ip        = f.private_ip
      zone              = f.zone
      instance_type     = f.instance_type
      data_disk_size_gb = f.data_disk_size_gb
      data_disk_device  = f.data_disk_device
      # 0 / [] on hosts without local NVMe. The storage role switches on
      # local_nvme_gb > 0, and an empty device list means "discover the devices
      # from facts" (AWS/Azure, where paths aren't knowable at plan time).
      local_nvme_gb      = f.local_nvme_gb
      local_nvme_devices = f.local_nvme_devices
    }
  }

  hostvars_yaml = {
    for n in local.all_hosts : n => merge(
      {
        ansible_host                 = try(var.vm_facts[n].public_ip, n)
        ansible_user                 = var.ssh_user
        ansible_ssh_private_key_file = local.ssh_key_expanded
      },
      # External etcd members have no Terraform facts and merge nothing.
      try(local.tf_hostvars[n], {})
    )
  }

  inventory_yaml = {
    all = {
      vars = {
        ansible_python_interpreter = "/usr/bin/python3"
      }
      hosts = local.hostvars_yaml
      children = {
        database_hosts = {
          hosts = { for n in var.database_hosts : n => {} }
        }
        etcd_cluster = {
          hosts = { for n in var.resolved_etcd_hosts : n => {} }
        }
        haproxy = {
          hosts = { for n in var.haproxy_hosts : n => {} }
        }
        backup_server = {
          hosts = { for n in var.backup_hosts : n => {} }
        }
      }
    }
  }

  credentials = {
    provider             = var.provider_name
    ssh_user             = var.ssh_user
    ssh_private_key_file = local.ssh_key_expanded
    ssh_public_key_file  = pathexpand(var.ssh_public_key_path)
    generated_at         = timestamp()
  }
}

resource "local_file" "inventory" {
  filename        = var.inventory_output_path
  file_permission = "0644"

  content = templatefile("${path.module}/templates/ansible_inventory.tmpl", {
    provider             = var.provider_name
    generated_at         = timestamp()
    ssh_user             = var.ssh_user
    ssh_private_key_file = local.ssh_key_expanded
    database_hosts       = local.database_inventory
    etcd_hosts           = local.etcd_inventory
    haproxy_hosts        = local.haproxy_inventory
    backup_hosts         = local.backup_inventory
  })
}

resource "local_file" "inventory_yaml" {
  filename        = var.inventory_yaml_output_path
  file_permission = "0644"
  content = join("\n", [
    "# Generated by Terraform — do not edit manually",
    "# Provider: ${var.provider_name} | Applied: ${timestamp()}",
    yamlencode(local.inventory_yaml),
  ])
}

resource "local_sensitive_file" "credentials" {
  filename        = var.credentials_output_path
  file_permission = "0600"
  content         = jsonencode(local.credentials)
}
