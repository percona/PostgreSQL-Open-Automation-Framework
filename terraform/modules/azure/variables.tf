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

variable "location" {
  type = string
}

variable "resource_group" {
  type = string
}

variable "image" {
  description = "publisher:offer:sku:version reference."
  type        = string
}

variable "image_plan" {
  description = <<-EOT
    Marketplace plan info, required for images that need terms acceptance
    (e.g. Rocky Linux, AlmaLinux). Leave null for images that don't need it
    (Canonical Ubuntu, RHEL pay-as-you-go via `RedHat` publisher, etc.).
    For Rocky 9: { publisher = "resf", product = "rockylinux-x86_64", name = "9-base" }.
  EOT
  type = object({
    publisher = string
    product   = string
    name      = string
  })
  default = null
}

variable "ssh_user" {
  type = string
}

variable "ssh_public_key" {
  type = string
}
