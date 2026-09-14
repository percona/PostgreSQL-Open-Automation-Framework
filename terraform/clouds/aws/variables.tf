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
    # How the size is honoured differs per cloud:
    #   gcp   — rounded UP to a whole number of 375 GB local SSD devices.
    #   aws   — fixed by the instance type; verified at plan time.
    #   azure — fixed by the SKU; a declaration the storage role acts on.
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
  type    = string
  default = "ubuntu"
}

variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_rsa.pub"
}

variable "ssh_private_key_path" {
  type    = string
  default = "~/.ssh/id_rsa"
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

# ── AWS-specific ─────────────────────────────────────────────────────────────

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "aws_ami" {
  description = "AMI ID. Leave empty to auto-select latest Ubuntu 22.04 LTS."
  type        = string
  default     = ""
}

variable "aws_vpc_id" {
  description = "Optional VPC ID. Empty → default VPC."
  type        = string
  default     = ""
}

variable "aws_subnet_id" {
  description = "Optional subnet ID. Empty → first subnet in resolved VPC."
  type        = string
  default     = ""
}
