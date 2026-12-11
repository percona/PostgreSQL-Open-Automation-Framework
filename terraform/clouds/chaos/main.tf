provider "chaos" {
  # null -> the provider reads CHAOS_API_TOKEN / CHAOS_API_URL from the env.
  api_token = var.chaos_api_token
  api_url   = var.chaos_api_url
}

# ── etcd resolution + validation locals ──────────────────────────────────────

locals {
  vm_names = [for v in var.vms : v.name]

  resolved_etcd_hosts = (
    length(var.etcd_hosts) > 0 ? var.etcd_hosts : var.database_hosts
  )

  unknown_database_hosts = [
    for n in var.database_hosts : n if !contains(local.vm_names, n)
  ]

  unknown_etcd_hosts = (
    length(var.etcd_hosts) > 0
    ? [for n in var.etcd_hosts : n if !contains(local.vm_names, n) && trimspace(n) == ""]
    : []
  )

  etcd_hosts_external = [
    for n in local.resolved_etcd_hosts : n if !contains(local.vm_names, n)
  ]

  # HAProxy + dedicated pgBackRest backup-server tiers select from vms[*].name,
  # just like database_hosts. Both are always provisioned (no external pass-
  # through like etcd), so any name not present in vms is an error.
  unknown_haproxy_hosts = [
    for n in var.haproxy_hosts : n if !contains(local.vm_names, n)
  ]

  unknown_backup_hosts = [
    for n in var.backup_hosts : n if !contains(local.vm_names, n)
  ]

  etcd_quorum_ok = !(var.enable_ha && length(local.resolved_etcd_hosts) < 3)
}

# ── Pre-flight ───────────────────────────────────────────────────────────────

resource "terraform_data" "preflight" {
  input = {
    vm_count       = length(var.vms)
    resolved_etcd  = local.resolved_etcd_hosts
    database_hosts = var.database_hosts
    enable_ha      = var.enable_ha
  }

  lifecycle {
    precondition {
      condition     = length(local.unknown_database_hosts) == 0
      error_message = "database_hosts contains unknown vm name: ${join(", ", local.unknown_database_hosts)}"
    }

    precondition {
      condition     = length(local.unknown_etcd_hosts) == 0
      error_message = "etcd_hosts contains unknown vm name: ${join(", ", local.unknown_etcd_hosts)}"
    }

    precondition {
      condition     = local.etcd_quorum_ok
      error_message = "HA requires at least 3 etcd nodes; only ${length(local.resolved_etcd_hosts)} resolved"
    }

    precondition {
      condition     = length(local.unknown_haproxy_hosts) == 0
      error_message = "haproxy_hosts contains unknown vm name: ${join(", ", local.unknown_haproxy_hosts)}"
    }

    precondition {
      condition     = length(local.unknown_backup_hosts) == 0
      error_message = "backup_hosts contains unknown vm name: ${join(", ", local.unknown_backup_hosts)}"
    }
  }
}

# ── Cloud module + shared inventory rendering ────────────────────────────────

module "vms" {
  source = "../../modules/chaos"

  vms                  = var.vms
  name_prefix          = var.chaos_name_prefix
  os_image             = var.chaos_os_image
  ssh_user             = var.ssh_user
  delete_after_days    = var.chaos_delete_after_days
  subnet_cidr          = var.chaos_subnet_cidr
  cluster_ports        = var.chaos_cluster_ports
  extra_firewall_rules = var.chaos_extra_firewall_rules

  depends_on = [terraform_data.preflight]
}

module "inventory" {
  source = "../../modules/inventory"

  provider_name              = "chaos"
  vm_facts                   = module.vms.vm_facts
  database_hosts             = var.database_hosts
  resolved_etcd_hosts        = local.resolved_etcd_hosts
  etcd_hosts_external        = local.etcd_hosts_external
  haproxy_hosts              = var.haproxy_hosts
  backup_hosts               = var.backup_hosts
  ssh_user                   = var.ssh_user
  ssh_private_key_path       = var.ssh_private_key_path
  ssh_public_key_path        = var.ssh_public_key_path
  inventory_output_path      = var.inventory_output_path
  inventory_yaml_output_path = var.inventory_yaml_output_path
  credentials_output_path    = var.credentials_output_path
}
