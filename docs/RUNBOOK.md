# FriendNet hub - runbook

Operational procedures for the hub. Infrastructure code lives in `../infra`.

Facts you will need:

| | |
|---|---|
| Instance | `i-0489fccf3bd48b989` (`friendnet-hub`), t4g.small, us-east-1a |
| Elastic IP | `100.62.153.82` (`eipalloc-008bb9dcc3c879a57`) |
| Tailscale IP | `100.84.14.114` |
| DNS | `hub.tavaresm.com` -> EIP, hosted at **IONOS** (not Route 53) |
| SSH | `ssh -i ~/.ssh/hermes_to_friendnet_hub ubuntu@100.84.14.114` (Tailscale only) |
| Fallback access | AWS SSM Session Manager (role `EC2-SSM-FriendnetHub`) |
| Backups | `s3://friendnet-hub-backups-388285581905/YYYY/MM/` |
| Alerts | SNS `mon-node-AlertTopic-F6M9ZSoAcWWl` -> tavaresm1@gmail.com |

---

## 1. The hub is unreachable

Work outside-in. There is no inbound SSH rule, so if Tailscale is down on the
box, SSH is impossible by design.

    # 1. Is the instance even running, and do its status checks pass?
    aws ec2 describe-instance-status --instance-ids i-0489fccf3bd48b989 \
      --region us-east-1 \
      --query 'InstanceStatuses[].{Inst:InstanceStatus.Status,Sys:SystemStatus.Status}'

`InstanceStatus: impaired` with `SystemStatus: ok` means the AWS host is fine
and the guest OS is the problem - that is what the 2026-12-04 OOM looked like.

    # 2. Read the console. --latest is MANDATORY on Nitro instances; without it
    #    you get the original boot log and will miss everything recent.
    aws ec2 get-console-output --instance-id i-0489fccf3bd48b989 \
      --region us-east-1 --latest --output text --query Output | tail -60

Look for `Out of memory: Killed process`.

    # 3. Shape of the failure, from outside the box
    aws cloudwatch get-metric-statistics --region us-east-1 \
      --namespace AWS/EC2 --metric-name NetworkOut \
      --dimensions Name=InstanceId,Value=i-0489fccf3bd48b989 \
      --start-time $(date -u -d '36 hours ago' +%Y-%m-%dT%H:%M:%S) \
      --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
      --period 3600 --statistics Sum

`NetworkOut` at exactly 0 means the network stack is dead even if CPU is not.

    # 4. Try SSM before rebooting - it may get you a shell without Tailscale
    aws ssm start-session --target i-0489fccf3bd48b989 --region us-east-1

    # 5. Last resort: stop/start. The EIP is elastic and survives, so DNS does
    #    not change. A soft reboot can be ignored by a wedged kernel; stop/start
    #    is more reliable.
    aws ec2 stop-instances  --instance-ids i-0489fccf3bd48b989 --region us-east-1
    # wait for "stopped", then
    aws ec2 start-instances --instance-ids i-0489fccf3bd48b989 --region us-east-1

Afterwards, journald is persistent (`/var/log/journal`) so the evidence
survives:

    sudo journalctl -b -1 --no-pager | grep -iE 'out of memory|oom-kill'

`task_memcg=...docker-<id>.scope` in that output names the container that was
killed; resolve it with `sudo docker ps -a --no-trunc | grep <id>`.

---

## 2. Restore Pangolin state from backup

Needed after a rebuild, or if the database is corrupted. **You need the private
age key from your password manager** - it is deliberately not on the hub.

    # On a trusted machine that holds the private key:
    aws s3 ls --recursive s3://friendnet-hub-backups-388285581905/ | tail
    aws s3 cp s3://friendnet-hub-backups-388285581905/2026/12/friendnet-hub-<STAMP>.tar.gz.age .

    age -d -i /path/to/friendnet-backup-key.txt \
      -o backup.tar.gz friendnet-hub-<STAMP>.tar.gz.age
    tar -xzf backup.tar.gz          # yields db.sqlite and state.tar

    # Copy to the hub, then on the hub:
    cd /opt/pangolin
    sudo docker compose down
    sudo cp db.sqlite config/db/db.sqlite
    sudo tar -C config -xf state.tar          # config.yml, key, traefik, letsencrypt
    sudo docker compose up -d

Verify before declaring success:

    curl -s -o /dev/null -w '%{http_code}\n' https://hub.tavaresm.com/   # expect 200
    sudo docker ps --format '{{.Names}}\t{{.Status}}'                     # 4 containers
    echo | openssl s_client -connect hub.tavaresm.com:443 \
      -servername hub.tavaresm.com 2>/dev/null | openssl x509 -noout -enddate

Note the Gerbil `key` file is part of this restore. Restoring an old one while
friends' Newt connectors hold newer config will break their tunnels - if the
restore is from a materially older backup, expect to re-pair sites.

---

## 3. Rebuild the hub from nothing

Only if the instance is genuinely unrecoverable. Confirm you have a restorable
backup **and** the private age key before you start.

1. Edit `infra/terraform/main.tf` and comment out the `prevent_destroy` guard
   on `aws_instance.hub`.
2. Optionally bump `ami_id` to a current Ubuntu 24.04 arm64 image.
3. `terraform apply` - this replaces the instance. The EIP stays put, so DNS
   needs no change.
4. `tailscale up` on the new box and approve it in the tailnet.
5. Install Pangolin. Either run the official installer, or restore state per
   section 2 - restoring is preferred because it preserves the org, sites,
   certificates and Gerbil key.
6. `cd infra/ansible && ansible-playbook site.yml`
7. Re-enable `prevent_destroy`.
8. Confirm `hub.tavaresm.com` serves 200 and the CloudWatch alarms are in `OK`.

---

## 4. Routine checks

    # Did last night's backup land?
    aws s3 ls --recursive s3://friendnet-hub-backups-388285581905/ | tail -5

    # Backup timer health
    systemctl status friendnet-backup.timer
    sudo journalctl -u friendnet-backup.service -n 40

    # Force a backup now
    sudo systemctl start friendnet-backup.service

    # Memory headroom, and confirm the container limit actually binds
    free -h
    sudo docker inspect -f '{{.Name}} {{.HostConfig.Memory}}' $(sudo docker ps -q)

    # Alarm state
    aws cloudwatch describe-alarms --region us-east-1 \
      --alarm-name-prefix friendnet-hub \
      --query 'MetricAlarms[].[AlarmName,StateValue]' --output table

A container memory limit of `0`, or one at or above total RAM, is **not**
protection - that was the 2026-12-04 failure. The Ansible `pangolin` role
asserts against this.

---

## 5. Lessons from the 2026-12-04 outage

- A memory limit above the host's RAM can never bind. Pangolin had a 2 GiB
  limit on a 1 GiB host, so the kernel OOM-killer took the whole box rather
  than Docker killing one container.
- `fwupd` and `udisks2` invoked the OOM killer. Neither has any purpose on a
  headless EC2 instance; both are now masked.
- Tailscale-only SSH is a good security posture and a single point of
  administrative failure. SSM is the second door - keep the instance role.
- `aws ec2 get-console-output` needs `--latest` on Nitro, or it silently
  returns only the first boot.
- Nothing noticed for 17 hours. Monitoring is not optional, and an alarm that
  lives in the same failure domain as the thing it watches is not monitoring.
