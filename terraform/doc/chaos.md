# Percona CHAOS Lab Setup

Use this guide to build a PostgreSQL HA cluster in CHAOS by hand, from an empty
machine to a running Patroni cluster. You run `terraform` from
`terraform/clouds/chaos/`.

CHAOS is Percona's internal lab. It runs Proxmox VMs behind a REST API, and the
privately distributed `percona/chaos` Terraform provider manages them. The
CHAOS root takes the same inputs as the public clouds (`vms`, `database_hosts`,
`etcd_hosts`, `haproxy_hosts`, `backup_hosts`, `enable_ha`). It writes the same
`ansible_inventory.yml`, `ansible_inventory.ini` and `credentials.json`, so the
Ansible layer runs on it unchanged.

**Tested:** 3 × `2c4g` Rocky Linux 9.7 VMs, etcd + Patroni + Percona Server for
PostgreSQL 18.7. All playbooks passed, and a second run reported `changed=0`.
The HAProxy and pgBackRest tiers have not been tried on CHAOS yet.

---

## 0. Before you start

You need:

- **Network:** the Percona network or VPN. The VMs only have addresses on
  `10.30.0.0/16`.
- **Tools:** Terraform 1.3 or newer and Ansible. Use the versions the rest of
  this repo uses.
- **CHAOS account:** your CHAOS / FreeIPA username (usually
  `firstname.lastname`).
- **SSH key on FreeIPA:** an SSH key pair whose **public key is registered on
  your FreeIPA account**. CHAOS copies the keys from FreeIPA onto each VM.
  Terraform never uploads a key. If the key on your laptop is not in FreeIPA,
  the VMs are created fine, but every SSH login fails. See
  [Troubleshooting](#7-troubleshooting).

## 1. Install the provider

The `percona/chaos` provider is not on the public Terraform Registry. Put the
binary you were given in the local plugin directory:

```bash
mkdir -p ~/.terraform.d/plugins/registry.terraform.io/percona/chaos/1.0.0/linux_amd64
cp terraform-provider-chaos_v1.0.0 \
   ~/.terraform.d/plugins/registry.terraform.io/percona/chaos/1.0.0/linux_amd64/
chmod +x ~/.terraform.d/plugins/registry.terraform.io/percona/chaos/1.0.0/linux_amd64/*
```

Use `darwin_arm64` and so on for other platforms. `terraform init` finds it there.

## 2. Set the API token

Create a token at <https://chaos.int.percona.com/api/tokens/>. Export it in the
shell you will run Terraform from:

```bash
export CHAOS_API_TOKEN='<your-token>'
# optional, only for a non-default endpoint:
# export CHAOS_API_URL=...
```

To keep it across sessions, put the line in `~/.bashrc`, or in a file with
mode `0600` that you `source`. You can also set `chaos_api_token` in
`terraform.tfvars` (it is gitignored), but then the token sits in plain text
on disk.

## 3. Write `terraform.tfvars`

```bash
cd terraform/clouds/chaos
cp terraform.tfvars.example terraform.tfvars
```

Set at least these:

| Variable | What to put |
|---|---|
| `ssh_user` | Your CHAOS / FreeIPA username. CHAOS installs **that account's** keys. Ansible logs in as this user. There is no default. |
| `ssh_private_key_path` | The private key whose public key is on your FreeIPA account. |
| `chaos_name_prefix` | A personal prefix, such as `jdoe-pg`. VMs are named `<prefix>-<vm name>`. Names must be unique across all of CHAOS. |
| `chaos_os_image` | `"Rocky Linux 9"` is the image the full stack is tested on. The default is `"Ubuntu 24.04"`. |

A small, cheap test cluster (this is the tested setup):

```hcl
vms = [
  { name = "node1", instance_type = "2c4g", storage_gb = 20 },
  { name = "node2", instance_type = "2c4g", storage_gb = 20 },
  { name = "node3", instance_type = "2c4g", storage_gb = 20 },
]
database_hosts = ["node1", "node2", "node3"]
enable_ha      = true

ssh_user             = "jdoe"            # your FreeIPA login
ssh_private_key_path = "~/.ssh/id_rsa"

chaos_name_prefix       = "jdoe-pg"
chaos_os_image          = "Rocky Linux 9"
chaos_delete_after_days = 1              # throwaway test: gone tomorrow
```

### How CHAOS differs from the public clouds

| Field | Public clouds | CHAOS |
|---|---|---|
| `instance_type` | Provider SKU (`m6i.xlarge`, …) | `"<cpu>c<mem>g"`, for example `"4c16g"`. cpu must be 2, 4, 8, 16 or 32. mem (GB) must be 4, 8, 16 or 32. |
| `storage_gb` | Size of a separate data disk | Size of the **root** disk: 20, 40, 60, 80, 100 or 200. CHAOS cannot attach a second disk. |
| `data_disk_device` (inventory) | Stable device path | `""`. The `storage` role skips the mount, so PGDATA is on the root filesystem (`/var/lib/postgresql/<major>/data`). Size `storage_gb` for your data. |
| `local_nvme_gb` | Optional | Not supported. Any value other than 0 fails the plan. |
| `public_ip` / `private_ip` | Different addresses | The same `10.30.x.x` address. |
| Zone | Cloud AZ/region | Always `chaos`. |
| VM name vs inventory name | Same | The VM is `<prefix>-node1` (also its Linux hostname). The inventory and Patroni member name stay `node1`. |

All of these rules are checked at plan time, before anything is created.

## 4. Create the VMs

```bash
terraform init
terraform validate
terraform plan -out=tfplan     # also checks chaos_os_image against the CHAOS API
terraform apply tfplan
```

Creation takes about 1.5 minutes. Terraform prints the IPs:

```
vm_ips = {
  "node1" = "10.30.51.160"
  "node2" = "10.30.51.159"
  "node3" = "10.30.51.154"
}
```

It also writes `ansible_inventory.yml`, `ansible_inventory.ini` and
`credentials.json` (mode 0600) in this folder.

**Check SSH before you run Ansible.** It saves a confusing Ansible failure
later:

```bash
ssh -i ~/.ssh/id_rsa <ssh_user>@10.30.51.160 'hostname; sudo -n true && echo sudo_ok'
# expected:  <prefix>-node1
#            sudo_ok
```

## 5. Install PostgreSQL HA with Ansible

```bash
cd ../../../ansible
./scripts/sync-inventory.sh chaos        # copies the 3 files into inventory/chaos/

ansible -i inventory/chaos/hosts.yml all -m ping

ansible-playbook -i inventory/chaos playbooks/00_prepare.yml   # ~1 min
ansible-playbook -i inventory/chaos playbooks/10_etcd.yml      # ~2 min
ansible-playbook -i inventory/chaos playbooks/20_patroni.yml   # ~2.5 min
ansible-playbook -i inventory/chaos playbooks/99_verify.yml
```

Only if you added HAProxy or backup VMs and listed them in
`haproxy_hosts` / `backup_hosts`:

```bash
ansible-playbook -i inventory/chaos playbooks/25_haproxy.yml -e haproxy_enabled=true
ansible-playbook -i inventory/chaos playbooks/30_backups.yml -e pgbackrest_enabled=true
```

Re-running any playbook is safe. A second run reports `changed=0`.

### Check the cluster

```bash
ssh <ssh_user>@<node1-ip> 'sudo patronictl -c /etc/patroni/patroni.yml list'
```

Expected: one `Leader` and two `Replica` members in state `streaming`, with lag 0.

```bash
ssh <ssh_user>@<node1-ip> \
  'ETCDCTL_API=3 etcdctl --endpoints=http://<node1-ip>:2379 endpoint health --cluster'
```

Expected: all three members `is healthy`.

## 6. Clean up

```bash
cd terraform/clouds/chaos
terraform destroy
```

If you forget, the VMs delete themselves after `chaos_delete_after_days`
(default **14**, range 0–30; `0` turns auto-delete off). You can change this
value without rebuilding the VMs.

## 7. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `Permission denied (publickey,gssapi-keyex,gssapi-with-mic)` on every VM | The key in `ssh_private_key_path` is not on your FreeIPA account. Add the matching public key to your FreeIPA profile. **The running VMs pick it up within minutes. No rebuild is needed.** A quick check: if your older CHAOS hosts also reject the key, it is not a Terraform problem. |
| SSH times out | You are not on the Percona network or VPN. |
| `terraform plan` fails on the image | `chaos_os_image` must exactly match an image name CHAOS offers, such as `"Rocky Linux 9"` or `"Ubuntu 24.04"`. |
| `instance_type` / `storage_gb` / `local_nvme_gb` rejected | See [How CHAOS differs](#how-chaos-differs-from-the-public-clouds). Only the listed sizes exist. |
| `Failed to query available provider packages` for `percona/chaos` | The provider binary is not in the plugin directory from step 1, or the path has the wrong version or platform. |
| CHAOS rejects the instance name as a duplicate | Another user has the same `<prefix>-<vm name>`. Change `chaos_name_prefix`. |

### Firewall

CHAOS applies firewall rules per instance. The provider **removes any rule
that is not declared in Terraform**, so do not add rules by hand in the CHAOS
UI. Every VM gets two rules, both from `chaos_subnet_cidr` (default
`10.30.0.0/16`):

- `chaos_cluster_ports` (default `5432,8008,2379,2380,5000,5001,7000`:
  PostgreSQL, Patroni REST, etcd client and peer, HAProxy read-write, read-only
  and stats).
- SSH (22), for VM-to-VM access such as pgBackRest and `scp`.

SSH from your workstation over the VPN works without a rule, but CHAOS blocks it
between VMs unless a rule allows it. Any other port between VMs is also blocked:
connections time out instead of being refused. A closed port that a rule allows
can time out too, so test with a service listening.

To open more ports between VMs, or to reach a port from outside the lab subnet
(for example HAProxy from the VPN range), add it to
`chaos_extra_firewall_rules`.

firewalld is inactive on the CHAOS images, so the Ansible `firewall` role does
nothing there.
