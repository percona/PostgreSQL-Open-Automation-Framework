# ── Shared variables (same shape across all clouds) ──────────────────────────

variable "vms" {
  description = "List of VMs to provision."
  type = list(object({
    name          = string
    instance_type = string
    storage_gb    = number

    # Optional local NVMe (ephemeral instance storage), mounted by the Ansible
    # storage role as a scratch volume ALONGSIDE the persistent data disk.
    # 0 (default) = none. Contents do not survive a stop/deallocate or host
    # maintenance event, so PGDATA stays on storage_gb.
    #
    # Not available on CHAOS — must stay 0 (validated below). Declared only to
    # keep the vms shape identical to the other clouds.
    local_nvme_gb = optional(number, 0)
  }))

  validation {
    condition     = length(var.vms) >= 1
    error_message = "vms must contain at least one entry"
  }

  validation {
    condition     = length(var.vms) == length(distinct([for v in var.vms : v.name]))
    error_message = "Duplicate vm name: vms[*].name must be unique"
  }

  validation {
    condition     = alltrue([for v in var.vms : v.local_nvme_gb >= 0])
    error_message = "local_nvme_gb must be >= 0"
  }

  # ── CHAOS-specific shape rules ─────────────────────────────────────────────
  # CHAOS has no instance-type catalogue; instance_type encodes CPU and RAM.
  validation {
    condition = alltrue([
      for v in var.vms : can(regex("^([0-9]+)c([0-9]+)g$", v.instance_type)) && (
        contains([2, 4, 8, 16, 32], tonumber(try(regex("^([0-9]+)c([0-9]+)g$", v.instance_type)[0], "0"))) &&
        contains([4, 8, 16, 32], tonumber(try(regex("^([0-9]+)c([0-9]+)g$", v.instance_type)[1], "0")))
      )
    ])
    error_message = "On CHAOS, instance_type must be \"<cpu>c<mem>g\" with cpu in {2,4,8,16,32} and mem (GB) in {4,8,16,32}, e.g. \"4c16g\"."
  }

  # storage_gb is the ROOT disk (CHAOS cannot attach a data disk) and CHAOS
  # only offers fixed sizes.
  validation {
    condition     = alltrue([for v in var.vms : contains([20, 40, 60, 80, 100, 200], v.storage_gb)])
    error_message = "On CHAOS, storage_gb is the root disk and must be one of 20, 40, 60, 80, 100, 200."
  }

  validation {
    condition     = alltrue([for v in var.vms : v.local_nvme_gb == 0])
    error_message = "local_nvme_gb is not supported on CHAOS (no local NVMe); leave it at 0."
  }
}

variable "database_hosts" {
  description = "Subset of vms[*].name in the database tier."
  type        = list(string)

  validation {
    condition     = length(var.database_hosts) >= 1
    error_message = "database_hosts must contain at least one entry"
  }
}

variable "etcd_hosts" {
  description = "Optional explicit etcd cluster members. Empty list falls back to database_hosts."
  type        = list(string)
  default     = []
}

variable "haproxy_hosts" {
  description = "Optional subset of vms[*].name to run HAProxy. Empty list = no HAProxy tier."
  type        = list(string)
  default     = []
}

variable "backup_hosts" {
  description = "Optional subset of vms[*].name to act as dedicated pgBackRest backup server(s). Empty list = no dedicated backup server."
  type        = list(string)
  default     = []
}

variable "enable_ha" {
  description = "When true, enforces a quorum of >= 3 resolved etcd members."
  type        = bool
  default     = false
}

variable "ssh_user" {
  description = "Your CHAOS (FreeIPA) username. CHAOS installs that account's SSH keys on every VM, and Ansible logs in as it."
  type        = string
}

variable "ssh_public_key_path" {
  description = "Recorded in credentials.json only — CHAOS manages key installation itself."
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}

variable "ssh_private_key_path" {
  description = "Private key matching a public key registered on your CHAOS/FreeIPA account."
  type        = string
  default     = "~/.ssh/id_rsa"
}

variable "inventory_output_path" {
  type    = string
  default = "./ansible_inventory.ini"
}

variable "inventory_yaml_output_path" {
  type    = string
  default = "./ansible_inventory.yml"
}

variable "credentials_output_path" {
  type    = string
  default = "./credentials.json"
}

# ── CHAOS-specific ───────────────────────────────────────────────────────────

variable "chaos_api_token" {
  description = "CHAOS API token. Null → the provider reads CHAOS_API_TOKEN from the environment (preferred)."
  type        = string
  sensitive   = true
  default     = null
}

variable "chaos_api_url" {
  description = "CHAOS API base URL. Null → provider default (or CHAOS_API_URL)."
  type        = string
  default     = null
}

variable "chaos_name_prefix" {
  description = "Prefix for CHAOS instance names (<prefix>-<vm name>). CHAOS hostnames are unique across the whole environment, so pick something personal."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.chaos_name_prefix))
    error_message = "chaos_name_prefix must be lowercase letters, digits and hyphens, not starting or ending with a hyphen."
  }
}

variable "chaos_os_image" {
  description = "CHAOS OS image name (validated against the CHAOS API at plan time), e.g. \"Ubuntu 24.04\", \"Ubuntu 22.04\", \"Rocky Linux 9\"."
  type        = string
  default     = "Ubuntu 24.04"
}

variable "chaos_delete_after_days" {
  description = "Auto-delete the VMs after this many days (0–30; 0 disables). Lab VMs should expire."
  type        = number
  default     = 14

  validation {
    condition     = var.chaos_delete_after_days >= 0 && var.chaos_delete_after_days <= 30
    error_message = "chaos_delete_after_days must be between 0 and 30."
  }
}

variable "chaos_subnet_cidr" {
  description = "CHAOS internal subnet. VM-to-VM cluster ports are opened from this range."
  type        = string
  default     = "10.30.0.0/16"
}

variable "chaos_cluster_ports" {
  description = "Comma-separated TCP ports opened from chaos_subnet_cidr on every VM: PostgreSQL, Patroni REST, etcd client/peer, HAProxy rw/ro/stats. SSH (22) is always opened from the same range."
  type        = string
  default     = "5432,8008,2379,2380,5000,5001,7000"
}

variable "chaos_extra_firewall_rules" {
  description = "Additional inbound rules applied to every VM, e.g. to reach HAProxy from your workstation's range. The provider removes any rule not declared here."
  type = list(object({
    source   = string
    port     = string
    protocol = string
    comment  = string
  }))
  default = []
}
