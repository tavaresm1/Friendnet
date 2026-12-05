# FriendNet hub - infrastructure as code

Everything needed for tav-control to rebuild or re-converge the FriendNet hub.

    infra/
      terraform/     AWS: security group, IAM, instance, EIP, backup bucket, alarms
      ansible/       OS hardening, Docker config, Pangolin compose, nightly backups

The hub itself is one EC2 instance in us-east-1 running Pangolin, Gerbil and
Traefik in Docker. See `../ARCHITECTURE.md` for what it does and
`../docs/RUNBOOK.md` for recovery procedures.

## Why this exists

On 2026-12-04 the hub ran out of memory on a 1 GiB `t4g.micro`, the kernel
OOM-killed the Pangolin container, the network stack died, and because SSH is
Tailscale-only the box became unreachable. It stayed down **17 hours** before
anyone noticed, because nothing was watching it. Everything in here either
prevents that specific failure or makes it loud.

## The hard rule: Terraform adopts, it does not recreate

Every AWS resource except the backup bucket, its IAM policy and the alarms
**already exists and is serving live traffic**. Run the import once:

    cd infra/terraform
    ./import.sh
    terraform plan

`terraform plan` must then propose **only additions** (the S3 bucket and its
settings, the `friendnet-hub-backup-write` inline policy, three CloudWatch
alarms). If it ever proposes to change or replace the instance, security group
or EIP, **stop** and reconcile the code with reality. Replacing the instance
destroys the Pangolin SQLite database, the Gerbil WireGuard private key and the
Let's Encrypt certificates.

Two guard rails are in place:

- `prevent_destroy = true` on `aws_instance.hub` and `aws_eip.hub`.
- `ignore_changes = [ami, user_data, user_data_base64]` on the instance, so
  drift in those attributes cannot silently trigger a replacement.

To rebuild deliberately, read `../docs/RUNBOOK.md` first.

## Secrets: there are none in this repo

Deliberate design, not an oversight.

| Secret | Where it lives | Why not here |
|---|---|---|
| Pangolin server secret, Traefik config token | `/opt/pangolin/config/config.yml` on the hub | Pangolin generates them; treated as **state**, captured by the nightly backup |
| Gerbil WireGuard private key | `/opt/pangolin/config/key` on the hub | Same - state, not config |
| Let's Encrypt account + certs | `/opt/pangolin/config/letsencrypt/` | Same |
| Pangolin admin password | Michael's password manager | Never needed by automation |
| Backup **private** age key | Michael's password manager, offline | If the hub held it, a hub compromise would expose all backup history |
| AWS credentials | EC2 instance role (`EC2-SSM-FriendnetHub`) for the hub; see below for tav-control | No long-lived keys on the hub at all |

The Ansible `pangolin` role therefore manages `docker-compose.yml` only, and
**never** templates `config.yml`. A rebuild restores state from the backup
bucket rather than regenerating secrets. That means there is no Ansible vault to
maintain and nothing sensitive to leak through git.

The only key material committed here is the backup **public** age recipient in
`ansible/group_vars/all.yml`, which is safe by definition.

## Backups

`ansible/roles/backup` installs a nightly systemd timer that:

1. Takes a consistent online SQLite snapshot (`sqlite3 .backup`, no downtime)
   and runs `PRAGMA integrity_check` - a corrupt snapshot is never uploaded.
2. Tars the rest of `/opt/pangolin/config` (config, Gerbil key, Traefik,
   Let's Encrypt), excluding logs.
3. Encrypts the archive with `age` to a public recipient.
4. Uploads to `s3://friendnet-hub-backups-388285581905/YYYY/MM/`.
5. Re-reads the object from S3 and compares its size, so a silent upload
   failure is reported as a failure.

The instance role grants `s3:PutObject` and `s3:ListBucket` **only** - no
`GetObject`, no `DeleteObject`. Combined with age encryption and bucket
versioning, a fully compromised hub can neither read, alter nor delete its own
backup history. This is the same client-side-encryption principle FriendNet
applies to friends' backups (`IDEAS.md` 1.1).

Restore procedure: `../docs/RUNBOOK.md`.

## Running it

From tav-control (the intended home) or the Hermes VM:

    # AWS infrastructure
    cd infra/terraform
    ./import.sh          # once, ever
    terraform plan
    terraform apply

    # Host configuration
    cd infra/ansible
    ansible-playbook site.yml --check --diff   # dry run first, always
    ansible-playbook site.yml

Useful tags: `--tags base`, `--tags docker`, `--tags pangolin`, `--tags backup`.

### Prerequisites on tav-control

Already present: Terraform 1.17.2, ansible-core 2.20.1, gh.

Still needed:

- `ansible-galaxy collection install ansible.posix` (used for swap and sysctl).
- AWS credentials. tav-control has no AWS CLI and no credentials today.
  Prefer a dedicated IAM user scoped to this stack over copying the `Hermes`
  user's keys around, and store them in `~/.aws/credentials` with mode 0600.
- The SSH key for the hub at `~/.ssh/hermes_to_friendnet_hub`, or adjust
  `ansible/inventory/hosts.yml`.

### Terraform state

Local by default, which means state lives on whichever machine ran it. If both
tav-control and the Hermes VM are going to apply, move state into S3 first or
they will fight. A backend block is sketched in `versions.tf`.

## What this does NOT manage

- **DNS.** `hub.tavaresm.com` is hosted at IONOS, outside AWS. The A record is
  maintained by hand. After any EIP change, check it - `terraform output
  dns_reminder` prints the value it should hold.
- **Tailscale enrolment.** `tailscale up` needs an auth key and is done by hand;
  auth keys are never baked into `user_data` or committed.
- **Pangolin application state.** Orgs, sites, resources and users are created
  through the dashboard or API, and captured by the backup, not by Ansible.
- **The Uptime Kuma monitor** on mon-aws. Uptime Kuma has no clean REST API for
  monitor creation, so the external check is still a manual step. The
  CloudWatch alarms here cover the same failure from inside AWS, independently
  of whether anything at home is up.
