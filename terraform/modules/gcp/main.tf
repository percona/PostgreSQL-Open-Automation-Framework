locals {
  vms_by_name = { for v in var.vms : v.name => v }

  # GCP sells local SSD in fixed 375 GB NVMe devices, so a local_nvme_gb request
  # is rounded UP to the next whole device. The machine type must support local
  # SSD (n1/n2/n2d/c2/c2d/m3/... ); 3rd-gen families (c3/c3d/z3) only take local
  # SSD on their `-lssd` variants, where the device count is fixed by the SKU and
  # local_nvme_gb must round to exactly that count.
  local_ssd_device_gb = 375

  local_ssd_count = {
    for k, v in local.vms_by_name :
    k => v.local_nvme_gb > 0 ? ceil(v.local_nvme_gb / local.local_ssd_device_gb) : 0
  }
}

resource "google_compute_disk" "data" {
  for_each = local.vms_by_name

  name = "${each.value.name}-data"
  type = "pd-balanced"
  zone = var.zone
  size = each.value.storage_gb
}

resource "google_compute_instance" "vm" {
  for_each = local.vms_by_name

  name         = each.value.name
  machine_type = each.value.instance_type
  zone         = var.zone

  boot_disk {
    initialize_params {
      image = var.image
    }
  }

  attached_disk {
    source      = google_compute_disk.data[each.key].self_link
    device_name = "${each.value.name}-data"
  }

  # Local NVMe scratch. Each block is one 375 GB device; the kernel exposes them
  # at /dev/disk/by-id/google-local-nvme-ssd-<index> in declaration order.
  dynamic "scratch_disk" {
    for_each = range(local.local_ssd_count[each.key])
    content {
      interface = "NVME"
    }
  }

  network_interface {
    network = "default"
    access_config {} # ephemeral public IP
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${var.ssh_public_key}"
  }

  tags = ["poaf"]
}
