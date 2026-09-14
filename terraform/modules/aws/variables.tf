variable "vms" {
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
}

variable "region" {
  type = string
}

variable "ami" {
  description = "AMI ID. Leave empty to auto-select latest Ubuntu 22.04 LTS."
  type        = string
  default     = ""
}

variable "vpc_id" {
  type    = string
  default = ""
}

variable "subnet_id" {
  type    = string
  default = ""
}

variable "ssh_user" {
  type = string
}

variable "ssh_public_key" {
  type = string
}
