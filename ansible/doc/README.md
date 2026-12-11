# Ansible layer

The Ansible layer of **PostgreSQL-Open-Automation-Framework** takes the VM fleet
provisioned by Terraform and installs a production-style PostgreSQL HA stack on top:
**Percona PPG (Percona PostgreSQL) + Patroni + etcd**, with optional pgBackRest
backups, HAProxy routing, and Percona Monitoring and Management (PMM).

> **Status (2026-05-31):** the full PostgreSQL HA stack is implemented — `common`,
> `storage`, `pg_repos`, `etcd`, `postgresql`, `patroni`, `haproxy`, and `pgbackrest`.
> A 3-node cluster bootstraps PostgreSQL + Patroni (leader-first, automatic failover)
> on top of etcd, with optional **HAProxy** routing in front (read-write `:5000`,
> read-only `:5001`) and optional **pgBackRest** backups (dedicated repository host
> over SSH, continuous WAL archiving, scheduled full/diff backups). All packages
> install from the **Percona PPG** repository by default. Only the **PMM** role is
> still a stub. See **[What works today](#what-works-today)** for the exact state.
>
> Tested live end-to-end on a **6-node Azure Rocky 9** fleet (3 database/etcd + 2
> HAProxy + 1 backup server): the whole `site.yml` ran green, Patroni elected a
> leader with two streaming replicas, write/read routing through HAProxy was
> confirmed, pgBackRest took a full backup with WAL archiving active, and a re-run
> reported `changed=0`. Also verified earlier on Ubuntu and a Rocky GCP fleet.

---

## How it relates to the Terraform layer

```
terraform/clouds/<cloud>/  --(terraform apply)-->  ansible_inventory.yml
                                                   ansible_inventory.ini
                                                   credentials.json

                                                          |
                                                          | ansible/scripts/sync-inventory.sh <cloud>
                                                          v

ansible/inventory/<cloud>/  --(ansible-playbook)-->  configured PG fleet
```

The two layers communicate via three files only. Ansible never reads Terraform state.
See **[handoff.md](handoff.md)** for the full contract.

---

## What works today

| Phase | Playbook | Status |
|---|---|---|
| OS prep | `00_prepare.yml` (`common`) | **Implemented** — packages, timezone, locale, chrony/NTP, sysctl, ulimits. Debian/Ubuntu + RHEL/Rocky. |
| Storage | `00_prepare.yml` (`storage`) | **Implemented** — formats the data disk and mounts it at `/var/lib/postgresql`. Skips etcd-only nodes. |
| etcd | `10_etcd.yml` | **Implemented** — 3-node cluster, Percona repo by default (or upstream binary). |
| PostgreSQL + Patroni | `20_patroni.yml` | **Implemented** — installs PG (`postgresql` role: install + prepare; Patroni owns config), bootstraps the cluster leader-first via `patroni`. |
| HAProxy | `25_haproxy.yml` | **Implemented** (optional) — read-write `:5000` / read-only `:5001` routing driven by Patroni's REST health checks. Gated by `haproxy_enabled`; targets the `haproxy` group. |
| Backups | `30_backups.yml` | **Implemented** (optional) — pgBackRest on a dedicated repo host (`backup_server`) over SSH: stanza, continuous WAL archiving, an initial full backup, and full/diff timers. Gated by `pgbackrest_enabled`. |
| Monitoring | `40_monitoring.yml` | **Stub** |
| Verify | `99_verify.yml` | **Implemented** — connectivity, storage mount, PG binary, etcd (members + health), Patroni (one leader + member count), and HAProxy routing (when `haproxy_enabled`). |

`site.yml` runs the whole pipeline: OS prep → etcd → PostgreSQL/Patroni → HAProxy
(optional) → backups/monitoring (stubs) → verify.

---

## Quick start

Prerequisites:

- Terraform apply has succeeded for one of the cloud roots (see `terraform/doc/<cloud>.md`).
- `ansible-core >= 2.15` installed on your workstation.
- Python 3 on each target VM (Ubuntu/Debian/RHEL-family base images include this).

```bash
# 1. Install the Ansible collections used by the roles
cd ansible
ansible-playbook --version            # sanity check
ansible-galaxy install -r requirements.yml

# 2. Pull the latest Terraform artifacts into the Ansible inventory
./scripts/sync-inventory.sh gcp       # or aws, azure, chaos

## Note: if a passphrase is required for the ssh key, start the agent and add the key
eval $(ssh-agent -s)
ssh-add ~/.ssh/id_rsa

## Verify the Ansible connectivity to the hosts
ansible -i inventory/gcp/hosts.yml all -m ping

# 3. OS prep → etcd → PostgreSQL + Patroni
ansible-playbook -i inventory/gcp playbooks/00_prepare.yml
ansible-playbook -i inventory/gcp playbooks/10_etcd.yml
ansible-playbook -i inventory/gcp playbooks/20_patroni.yml

# 3b. (optional) HAProxy routing — only if you provisioned haproxy nodes
ansible-playbook -i inventory/gcp playbooks/25_haproxy.yml -e haproxy_enabled=true

# 3c. (optional) pgBackRest backups — only if you provisioned a backup server.
#     NOTE: this enables WAL archiving, which triggers a one-time rolling restart.
ansible-playbook -i inventory/gcp playbooks/30_backups.yml -e pgbackrest_enabled=true

# 4. Verify (etcd + Patroni; HAProxy + pgBackRest too when their toggles are set)
ansible-playbook -i inventory/gcp playbooks/99_verify.yml
```

`site.yml` runs the full pipeline in one shot (add `-e haproxy_enabled=true` to
include HAProxy):

```bash
ansible-playbook -i inventory/gcp playbooks/site.yml \
  -e haproxy_enabled=true -e pgbackrest_enabled=true     # or aws, azure, chaos
```

Re-running any of these is safe — the roles are idempotent (a second run reports
`changed=0` and does **not** restart a healthy cluster; Patroni config changes
reload via SIGHUP rather than restart).

---

## Manual inventory (servers from a system engineer, no Terraform)

If the VMs are provisioned outside Terraform — by a system engineer, an existing bare-metal pool, or another tool — skip `sync-inventory.sh` and write the inventory by hand.

### 1. Create the inventory directory

```bash
mkdir -p ansible/inventory/manual/group_vars/all
```

Use any name you like in place of `manual` (`bare-metal`, `prod`, etc.). The playbooks only care that `-i inventory/<name>` points at a directory with the expected files.

### 2. Write `hosts.yml`

This is the **only** inventory file you need. Do not create `hosts.ini` — it is a read-only compatibility artifact that `sync-inventory.sh` generates automatically from the YAML. Maintaining both by hand creates a sync hazard.

```yaml
# ansible/inventory/manual/hosts.yml
all:
  children:
    database_hosts:
      hosts:
        node1: {}
        node2: {}
        node3: {}
    etcd_cluster:
      hosts:
        node1: {}
        node2: {}
        node3: {}
  hosts:
    node1:
      ansible_host: 192.168.1.10          # public/jump IP used for SSH
      ansible_user: rocky
      ansible_ssh_private_key_file: /root/.ssh/id_rsa
      private_ip: 10.0.0.10               # internal IP — Patroni peers + etcd cluster URLs
      zone: dc1-rack-a                    # failover-domain label (any string)
      instance_type: bare-metal-large     # drives shared_buffers calculation
      data_disk_device: /dev/sdb          # block device the storage role will format + mount
      data_disk_size_gb: 500
    node2:
      ansible_host: 192.168.1.11
      ansible_user: rocky
      ansible_ssh_private_key_file: /root/.ssh/id_rsa
      private_ip: 10.0.0.11
      zone: dc1-rack-b
      instance_type: bare-metal-large
      data_disk_device: /dev/sdb
      data_disk_size_gb: 500
    node3:
      ansible_host: 192.168.1.12
      ansible_user: rocky
      ansible_ssh_private_key_file: /root/.ssh/id_rsa
      private_ip: 10.0.0.12
      zone: dc1-rack-c
      instance_type: bare-metal-large
      data_disk_device: /dev/sdb
      data_disk_size_gb: 500
```

Per-host variables:

| Variable | Required | Purpose |
|---|---|---|
| `ansible_host` | Yes | Reachable IP or hostname used for SSH |
| `ansible_user` | Yes | SSH login user |
| `ansible_ssh_private_key_file` | Yes | Path to the SSH private key on **your workstation** |
| `private_ip` | See below | Internal IP for etcd peer URLs and Patroni replication |
| `zone` | Yes | Failure-domain label (rack, AZ, datacenter — any string) |
| `instance_type` | Yes | Drives `shared_buffers` and `max_connections` calculations in role defaults |
| `data_disk_device` | Yes (DB nodes) | Block device the `storage` role will format and mount at `/var/lib/postgresql` |
| `data_disk_size_gb` | Yes (DB nodes) | Size of that device in GiB |
| `local_nvme_gb` | No | GiB of ephemeral local NVMe on the node. `0` or absent = none. Any value `> 0` makes the `storage` role format and mount the NVMe at `/var/lib/pgsql_fast`. |
| `local_nvme_devices` | No | Explicit local NVMe device paths. Omit (or leave `[]`) to let the `storage` role discover them from `ansible_devices` by model. |

**When `private_ip` is required vs optional:**

The etcd role builds a cluster peer list that every node must agree on. It uses
`private_ip | default(ansible_host)`, so if `private_ip` is absent it falls back to
`ansible_host`. Whether that fallback is correct depends on your network:

- **Single-NIC host** (typical bare-metal): `ansible_host` IS the internal IP — omit
  `private_ip` and the fallback works correctly.
- **Multi-homed host** (cloud VM with a public IP for SSH and a separate internal IP for
  cluster traffic): `ansible_host` is the public IP. You must set `private_ip` to the
  internal IP, otherwise etcd and Patroni advertise a public address and cluster
  communication crosses the internet — or fails if firewall rules block the peer ports.

When Terraform provisions the VMs it knows both IPs definitively, so it always emits
`private_ip`. For a hand-written inventory, set it whenever `ansible_host` is a public
address that differs from the internal cluster address.

> **etcd-only nodes** (`etcd_cluster` members that are not in `database_hosts`) do not
> need `data_disk_device` or `data_disk_size_gb` — the `storage` role skips them.

### 3. Write `credentials.json`

```bash
cat > ansible/inventory/manual/credentials.json <<'EOF'
{
  "ssh_user": "rocky",
  "ssh_private_key_file": "/root/.ssh/id_rsa",
  "ssh_public_key_file": "/root/.ssh/id_rsa.pub",
  "provider": "bare-metal"
}
EOF
chmod 600 ansible/inventory/manual/credentials.json
```

This file is referenced via `vars_files:` in every play. Keep it mode `0600` — it is gitignored.

### 4. Write `group_vars/all/cloud.yml`

```yaml
# ansible/inventory/manual/group_vars/all/cloud.yml
provider: bare-metal
region: dc1

# Override any role default here, e.g.:
# timezone: America/New_York
# etcd_install_method: binary   # if the Percona repo is unreachable
```

### 5. Run the playbooks

Exactly the same commands as the Terraform path, just pointing at your directory:

```bash
cd ansible
ansible-galaxy install -r requirements.yml          # first time only

# Optional: if the SSH key has a passphrase
eval $(ssh-agent -s) && ssh-add /root/.ssh/id_rsa

ansible-playbook -i inventory/manual playbooks/00_prepare.yml
ansible-playbook -i inventory/manual playbooks/10_etcd.yml
ansible-playbook -i inventory/manual playbooks/99_verify.yml
```

---

## Configuration

### Where variables live

The framework loads variables from three places, lowest precedence first:

| Layer | Location | Use it for |
|---|---|---|
| **Role defaults** | `roles/<role>/defaults/main.yml` | Framework defaults a cloud may want to override — `timezone`/`locale` (`common`), `etcd_*` ports/scheme/`etcd_install_method` (`etcd`), `postgres_mount_point`/`postgres_data_disk_fs` (`storage`). |
| **Cross-play globals** | `playbooks/group_vars/all.yml`, `playbooks/group_vars/database_hosts.yml` | Values used across multiple plays — `cluster_name`, `pg_distribution`, `postgres_version`, feature toggles. |
| **Per-cloud overrides** | `inventory/<cloud>/group_vars/all/cloud.yml` | `provider`, `region`, and **overrides of any role default** for that cloud. Hand-edited; survives `sync-inventory.sh`. |
| **Per-host overrides** | `host_vars/<name>.yml` | Rare — e.g. an external etcd member's SSH details. |

> There is no top-level `ansible/group_vars/` — it was removed because Ansible only
> auto-loads `group_vars/` next to the inventory or the playbooks. **Precedence note:**
> `playbooks/group_vars/` *outranks* `inventory/<cloud>/group_vars/`, so to override a
> value per-cloud it must come from a **role default** (which inventory group_vars beat),
> not from `playbooks/group_vars/`.

### Storage (data disk + optional local NVMe)

The `storage` role runs as part of `00_prepare.yml` on every host in `database_hosts`.
It prepares up to two volumes, and skips either one when the inventory doesn't describe it.

**The persistent data disk** — this is where PostgreSQL's `data_directory` lives:

1. Skipped entirely if `data_disk_device` is absent — etcd-only nodes that carry
   no data disk are left untouched.
2. Creates a filesystem on `data_disk_device` (default: `ext4`).
3. Creates the mount point directory if it does not exist.
4. Mounts the disk and writes a persistent `fstab` entry (mount options: `defaults,noatime`).

**The local NVMe scratch volume** — only when `local_nvme_gb > 0`:

1. Resolves the device list: the inventory's `local_nvme_devices` when set (GCP), otherwise
   discovery from `ansible_devices` by model string (AWS, Azure). Fails loudly when the
   inventory asks for local NVMe and the node has none.
2. Stripes the devices into a RAID-0 array (`/dev/md0`) when there is more than one, and
   records it in `mdadm.conf` so it reassembles on boot. A single device is used directly.
3. Creates a filesystem on the result (default: `ext4`) and mounts it at
   `/var/lib/pgsql_fast` with `defaults,noatime,nofail`.
4. Chowns the mount to `postgres` once that user exists — on a first run it does not yet
   (the `postgresql` role runs in a later play), so ownership converges on the next pass.

> **The local NVMe mount is ephemeral.** Its contents are lost on stop/deallocate and on
> host maintenance. PGDATA deliberately stays on the persistent data disk; use the NVMe
> mount for temp tablespaces, sorts and other rebuildable data. Never point a pgBackRest
> repository at it. `nofail` is in the mount options for exactly this reason — a node
> that comes back without the device must still boot.

The role is **idempotent**: re-running `00_prepare.yml` on a host with a formatted,
mounted disk reports `changed=0` and does not reformat or remount.

**Variables** (role defaults, override per-cloud in `inventory/<cloud>/group_vars/all/cloud.yml`):

| Variable | Default | Notes |
|---|---|---|
| `postgres_mount_point` | `/var/lib/postgresql` | Mount path. PostgreSQL's `data_directory` will live under a version-specific subdirectory here once the `postgresql` role lands. |
| `postgres_data_disk_fs` | `ext4` | Filesystem type. `xfs` is also a good choice for high-WAL-volume workloads. |
| `local_nvme_mount_point` | `/var/lib/pgsql_fast` | Where the ephemeral local NVMe volume is mounted. |
| `local_nvme_fs` | `ext4` | Filesystem for the scratch volume. `xfs` works too if `xfsprogs` is installed. |
| `local_nvme_mount_opts` | `defaults,noatime,nofail` | `nofail` keeps a missing ephemeral device from blocking boot. |
| `local_nvme_raid_device` | `/dev/md0` | Stripe target when the node has more than one local NVMe device. |
| `local_nvme_owner` / `local_nvme_group` | `postgres` | Ownership applied to the mount once that user exists. |
| `local_nvme_model_regex` | see defaults | Device models identifying instance-store NVMe, used when the inventory carries no explicit device paths. |

**Per-host inputs** (set in the inventory, not as group vars):

| Variable | Notes |
|---|---|
| `data_disk_device` | Stable device path for the data disk — e.g. `/dev/disk/by-id/google-node1-data` (GCP), `/dev/disk/by-id/nvme-...` (AWS), `/dev/sdb` (bare-metal). Use a stable path, not `sdX`, which can shift on reboot. Omit on etcd-only nodes. |
| `data_disk_size_gb` | Informational only (not used by the role today; carried in inventory for future capacity checks). |
| `local_nvme_gb` | GiB of ephemeral local NVMe. `0`/absent skips the whole local-NVMe path; `> 0` enables it. Set by Terraform from `vms[].local_nvme_gb`. |
| `local_nvme_devices` | Explicit device paths, as a list (YAML inventory) or a comma-joined string (INI). Empty/absent means discover by device model. |

### Choosing the PostgreSQL version (and the repository it pulls from)

The `postgres_version` variable in `playbooks/group_vars/all.yml` is the single
source of truth for which Percona PPG repository every role installs from:

```yaml
postgres_version: 17          # PPG ships 16 and 17
```

`pg_repos` reads this and runs `percona-release setup -y ppg-<postgres_version>`,
which enables the matching Percona PPG repo on the host. Every consumer role
(`etcd`, `postgresql`, `patroni` today; `pgbackrest`, `pmm_client` when they land)
defaults to installing from this same repo.

**Per-role override.** Each consumer role exposes a `<role>_percona_repo`
variable defaulting to `pg_percona_repo` (i.e. `ppg-<postgres_version>`). Set it
in `inventory/<cloud>/group_vars/all/cloud.yml` to pin a specific component to a
different `ppg-<N>` than the cluster-wide version — useful, for example, to test
a new etcd from `ppg-17` while the rest of the stack stays on `ppg-16`:

```yaml
postgres_version: 16
etcd_percona_repo: ppg-17
```

Available override hooks: `etcd_percona_repo`, `postgresql_percona_repo`,
`patroni_percona_repo`, `pgbackrest_percona_repo`, `pmm_client_percona_repo`.

### etcd install source

etcd is installed from the **Percona PPG repository by default** — this is
automation for Percona customers, so etcd comes from Percona's curated,
security-maintained packages. The role exposes one switch (a role default,
override it per-cloud in `inventory/<cloud>/group_vars/all/cloud.yml`):

```yaml
etcd_install_method: package   # default — apt/yum from the Percona ppg-<version> repo
# etcd_install_method: binary  # alternative — upstream static release tarball
```

- **`package`** (default): delegates repo setup to `pg_repos`
  (`percona-release setup -y ppg-<postgres_version>`) and installs etcd from
  Percona's repo (`etcd etcd-server etcd-client` on Debian/Ubuntu;
  `etcd python3-python-etcd` + EPEL on RHEL/Rocky). etcd then runs under a
  systemd unit managed by this role, reading `/etc/etcd/etcd.conf.yaml`.
- **`binary`**: downloads the pinned upstream etcd release (`etcd_version`,
  default `3.5.30`) to `/usr/local/bin`. Useful for air-gapped or non-Percona
  environments.

Either way the cluster topology is derived from the `etcd_cluster` inventory
group and each host's `private_ip`. Useful etcd knobs (all role defaults, all
overridable):

| Variable | Default | Notes |
|---|---|---|
| `etcd_install_method` | `package` | `package` (Percona) or `binary` (upstream) |
| `etcd_percona_repo` | `{{ pg_percona_repo }}` (= `ppg-{{ postgres_version }}`) | Percona repo enabled for the package method |
| `etcd_client_port` / `etcd_peer_port` | `2379` / `2380` | |
| `etcd_scheme` | `http` | set `https` once you wire up certs |
| `etcd_version` | `3.5.30` | binary method only |

### PostgreSQL + Patroni

`20_patroni.yml` runs two roles on `database_hosts`:

- **`postgresql`** — installs the PPG PostgreSQL packages and *prepares* the host:
  it masks the packaged `postgresql` systemd unit, drops Debian's auto-created
  cluster, and creates an empty `data_dir` on the mounted disk. It does **not**
  `initdb`, write `postgresql.conf`, or start a server — Patroni owns all of that.
- **`patroni`** — installs `percona-patroni`, renders `/etc/patroni/patroni.yml`
  (etcd3 DCS pointed at every `etcd_cluster` member; bootstrap `initdb`/`pg_hba`
  with `scram-sha-256`), and brings the cluster up **leader-first**: it starts
  `database_hosts[0]`, waits on the Patroni REST `/primary` endpoint until it is the
  running primary, then starts the rest as replicas. Config changes **reload**
  (SIGHUP), not restart.

**Credentials.** The superuser and replication passwords are generated once and
persisted under `inventory/<cloud>/.patroni_*.pass` (gitignored) so re-runs reuse
them. Override with `patroni_superuser_password` / `patroni_replication_password`.

Useful Patroni knobs (role defaults, override per-cloud):

| Variable | Default | Notes |
|---|---|---|
| `patroni_restapi_port` | `8008` | Patroni REST API / health-check port |
| `patroni_watchdog_mode` | `off` | cloud VMs rarely expose `/dev/watchdog`; set `automatic`/`required` where one exists |
| `patroni_postgresql_parameters` | replication-tuned map | `archive_mode` stays `off` until the pgbackrest role lands |
| `patroni_pg_hba` | scram-sha-256 rules | client + replication access |

### Connection routing (HAProxy)

`25_haproxy.yml` (optional) configures HAProxy on the `haproxy` group as a TCP
load balancer in front of the cluster, using Patroni's REST API to find the leader
and replicas — so failover is followed automatically with no reconfiguration:

| Port | Pool | Health check | Routes to |
|---|---|---|---|
| `5000` | `primary` | `OPTIONS /primary` → 200 | the current **leader** (read-write) |
| `5001` | `standbys` | `OPTIONS /replica` → 200 | streaming **replicas** (read-only) |
| `7000` | `stats` | — | HAProxy stats UI |

Gated by `haproxy_enabled` (default `false`) — set it (or pass `-e haproxy_enabled=true`)
once you've provisioned HAProxy nodes (Terraform `haproxy_hosts`). Installs the distro
`haproxy` by default; set `haproxy_use_percona_repo: true` + `haproxy_package: percona-haproxy`
for Percona's build. On RHEL/Rocky the role sets the `haproxy_connect_any` SELinux
boolean so HAProxy can bind the custom ports and dial the backends.

### Backups (pgBackRest)

`30_backups.yml` (optional) configures [pgBackRest](https://pgbackrest.org/) with a
**dedicated repository host** — the `backup_server` group (Terraform `backup_hosts`) —
which the database nodes reach over passwordless SSH. The repository lives on the
backup host's mounted data disk.

What the role does, in one play across both tiers:

1. Installs `percona-pgbackrest` on the DB nodes and the repo host; creates the
   `postgres` user on the repo host.
2. Builds an any-to-any passwordless **SSH mesh** for the `postgres` user (one ed25519
   key generated once on the control node, persisted under `inventory/<cloud>/`
   gitignored, installed on every host).
3. Renders the repo-host config (lists every DB node so pgBackRest auto-finds the
   primary; `backup-standby=y` offloads backups to a replica) and the DB-agent config.
4. Runs `stanza-create`, then enables **continuous WAL archiving** — it sets
   `archive_mode=on` + `archive_command` in Patroni's DCS via `patronictl edit-config`
   and performs a **controlled rolling restart** (replicas first, then the leader),
   since `archive_mode` is restart-only.
5. Takes an initial full backup and installs `systemd` **timers** for scheduled
   full + differential backups on the repo host.

Gated by `pgbackrest_enabled` (default `false`). Key knobs (role defaults):

| Variable | Default | Notes |
|---|---|---|
| `pgbackrest_stanza` | `{{ cluster_name }}` | one stanza for the whole cluster |
| `pgbackrest_repo_path` | `<mount>/pgbackrest` | repo dir on the backup host's data disk |
| `pgbackrest_retention_full` | `4` | full backups to keep (with their WAL) |
| `pgbackrest_backup_standby` | `true` | back up from a replica, not the primary |
| `pgbackrest_backups` | full (Sun) + diff (Mon–Sat) | `OnCalendar` schedules for the timers |

> **One-time restart:** enabling pgBackRest flips `archive_mode` on, which requires a
> PostgreSQL restart. The role does this as a rolling restart (replicas → leader). Plan
> for it, or stage `pgbackrest_enabled` during a maintenance window.

Day-2 backup/restore commands are in [runbook.md](runbook.md).

### Host firewall (firewalld)

Some images ship with `firewalld` running and only `ssh` allowed. Oracle Linux 9 on
Azure is one of them. On those hosts the cluster nodes cannot reach each other, and etcd
never forms quorum: `10_etcd.yml` fails at *"wait for this member to report healthy"*,
and the etcd log shows `dial tcp <peer>:2380: connect: no route to host`.

To handle this, each role opens its own TCP ports before it starts its service:

| Role | Ports | Hosts |
|---|---|---|
| `etcd` | `2379`, `2380` (client, peer) | `etcd_cluster` |
| `patroni` | `5432`, `8008` (PostgreSQL, Patroni REST API) | `database_hosts` |
| `haproxy` | `5000`, `5001`, `7000` (read-write, read-only, stats) | `haproxy` |

How it behaves:

- It acts **only when `firewalld` is active**. If firewalld is stopped or not installed
  (stock Rocky, Debian, Ubuntu images), nothing changes.
- It never installs, enables or disables a firewall. It only adds ports, both to the
  running config and the permanent config, so they survive a reboot.
- It is idempotent: a re-run with the ports already open reports `changed=0`.
- `pgbackrest` needs no extra ports; it uses SSH. `ufw` (Debian/Ubuntu) is not handled.
- It covers the **in-guest** firewall only. Cloud security groups / NSGs are managed by
  Terraform.

Variables (defaults of the shared `firewall` role; override in
`inventory/<cloud>/group_vars/all/cloud.yml`):

| Variable | Default | Notes |
|---|---|---|
| `firewall_manage` | `true` | Set `false` if you manage the host firewall yourself. Then you must open the ports above before running the playbooks. |
| `firewall_zone` | `""` | firewalld zone to open ports in. Empty means the interface's default zone (normally `public`). |

### Switching PostgreSQL distributions

By default the framework targets **Percona PPG**. Community **PGDG** is the
selectable alternative via `playbooks/group_vars/all.yml`:

```yaml
pg_distribution: pgdg
```

PPG is the better-tested path; the PGDG branch in `pg_repos` is not yet
implemented and the role will fail loudly if `pg_distribution: pgdg` is set.
(Per-cloud override of `pg_distribution` will become available once the
`postgresql` role moves it into role defaults — see the precedence note above.)

### Operating-system support

The implemented roles support **Debian/Ubuntu** and **RHEL/Rocky** (the `common` role
branches on `ansible_os_family` for package names, the chrony service name, and locale
handling; the `etcd` package method uses apt or yum/dnf accordingly). Both paths have
been tested live — the GCP fleet runs Rocky Linux and Ubuntu 24.04 has also been
verified end-to-end.

---

## What gets installed

| Tier | Components | State |
|---|---|---|
| OS prep | packages, timezone, locale, chrony/NTP, sysctl, ulimits | **Done** |
| Storage | mkfs + mount of the data disk at `/var/lib/postgresql` | **Done** |
| etcd | 3-node etcd cluster on the `etcd_cluster` group (Percona repo by default) | **Done** |
| PostgreSQL | PPG packages installed + host prepared; `data_directory` under the mounted disk (Patroni initializes it) | **Done** |
| Patroni | DCS-backed automatic failover, REST API on each node, leader-first bootstrap, systemd unit | **Done** |
| Routing *(optional)* | HAProxy with R/W (`:5000`) and R/O (`:5001`) endpoints driven by Patroni's REST API | **Done** |
| Backups *(optional)* | pgBackRest on a dedicated repo host (SSH), continuous WAL archiving + full/diff schedule | **Done** |
| Monitoring *(optional)* | PMM client registered against your PMM server | Planned |

Optional components are enabled via group vars / `-e` (e.g. `haproxy_enabled: true`,
`pgbackrest_enabled: true`).

---

## Further reading

- **[handoff.md](handoff.md)** — the Terraform-to-Ansible file contract, in detail.
- **[runbook.md](runbook.md)** — day-2 operations (etcd checks today; switchover,
  replica reinit, rolling restart planned).
- `terraform/doc/README.md` — per-cloud provisioning guides.
- The `ansible/CLAUDE.md` file (gitignored) — internal design notes for contributors
  working with Claude Code sessions.
