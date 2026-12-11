variable "vms" {
  description = "VMs to provision. instance_type is \"<cpu>c<mem>g\" (e.g. \"4c16g\"); storage_gb is the root disk size."
  type = list(object({
    name          = string
    instance_type = string
    storage_gb    = number
    local_nvme_gb = optional(number, 0)
  }))
}

variable "name_prefix" {
  description = "Prefix for CHAOS instance names (CHAOS hostnames are environment-wide unique)."
  type        = string
}

variable "os_image" {
  description = "CHAOS OS image name, e.g. \"Ubuntu 24.04\" or \"Rocky Linux 9\"."
  type        = string
}

variable "ssh_user" {
  description = "CHAOS (FreeIPA) account whose SSH keys CHAOS installs on every VM."
  type        = string
}

variable "delete_after_days" {
  description = "Auto-delete instances after this many days (0 disables). Null leaves it to CHAOS."
  type        = number
  default     = null
}

variable "subnet_cidr" {
  description = "CHAOS internal subnet that VM-to-VM traffic comes from."
  type        = string
}

variable "cluster_ports" {
  description = "Comma-separated TCP ports opened to subnet_cidr on every VM."
  type        = string
}

variable "extra_firewall_rules" {
  description = "Additional inbound firewall rules applied to every VM."
  type = list(object({
    source   = string
    port     = string
    protocol = string
    comment  = string
  }))
  default = []
}
