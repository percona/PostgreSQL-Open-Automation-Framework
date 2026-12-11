output "vm_ips" {
  description = "Map of vm name → IP (CHAOS has a single address per VM)."
  value       = { for k, v in chaos_instance.vm : k => v.ip_address }
}

output "vm_facts" {
  description = "Per-VM facts surfaced into the Ansible inventory."
  value = {
    for k, v in chaos_instance.vm : k => {
      public_ip     = v.ip_address
      private_ip    = v.ip_address
      zone          = "chaos"
      instance_type = local.vms_by_name[k].instance_type
      # Root disk size — there is no separate data disk on CHAOS.
      data_disk_size_gb = local.vms_by_name[k].storage_gb
      # Empty -> the Ansible storage role skips the data-disk mount and PGDATA
      # stays on the root filesystem.
      data_disk_device   = ""
      local_nvme_gb      = 0
      local_nvme_devices = []
    }
  }
}

output "vms" {
  value = {
    for k, v in chaos_instance.vm : k => {
      name       = v.name
      id         = v.id
      ip_address = v.ip_address
      os         = v.os
    }
  }
}
