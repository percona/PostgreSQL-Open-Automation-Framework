output "vm_ips" {
  description = "Map of vm name → public IP."
  value       = { for k, v in azurerm_public_ip.pip : k => v.ip_address }
}

output "vm_facts" {
  description = "Per-VM facts surfaced into the Ansible inventory."
  value = {
    for k, v in azurerm_linux_virtual_machine.vm : k => {
      public_ip  = azurerm_public_ip.pip[k].ip_address
      private_ip = v.private_ip_address
      # Azure carries a 'location' (region) and an optional 'zones' list; this
      # module does not pin zones, so 'zone' here is the region. Patroni roles
      # can use it as a coarse failover-domain hint.
      zone              = v.location
      instance_type     = v.size
      data_disk_size_gb = local.vms_by_name[k].storage_gb
      # Azure data disks are attached on the SCSI controller at the LUN we set
      # in main.tf (LUN 10). The kernel exposes them under /dev/disk/azure/.
      data_disk_device = "/dev/disk/azure/scsi1/lun10"

      # Local NVMe ships with the SKU (Lsv2/Lsv3/Lasv3, v6 families) and has no
      # Terraform knob, and azurerm exposes no SKU-capacity data source to check
      # it against — so this is the operator's declaration, passed straight
      # through. The Ansible storage role discovers the devices by model string
      # ("Microsoft NVMe Direct Disk") and fails loudly if none are present.
      local_nvme_gb      = local.vms_by_name[k].local_nvme_gb
      local_nvme_devices = []
    }
  }
}

output "vms" {
  value = {
    for k, v in azurerm_linux_virtual_machine.vm : k => {
      name       = v.name
      public_ip  = azurerm_public_ip.pip[k].ip_address
      private_ip = v.private_ip_address
      location   = v.location
    }
  }
}
