# Architecture

## Components

### The Hub (hub.tavaresm.com)
Runs on a small AWS EC2 instance (t4g.small) with a static Elastic IP, DNS
pointed at it. Three containers, via Docker Compose:

| Container | Role |
|---|---|
| **Pangolin** | Dashboard, API, user/access management, issues session tokens to connectors |
| **Gerbil** | Owns the WireGuard interface; brings up/down tunnels to each connector |
| **Traefik** | Terminates TLS (auto Let's Encrypt certs), reverse-proxies HTTP(S) resources |

Only the Hub has a public IP and open ports (443/tcp, 80/tcp, 51820/udp,
21820/udp). No participant's home network needs any inbound port open.

**Status: deployed.** Live at hub.tavaresm.com since 2026-12-04. Infrastructure
is code (Terraform + Ansible) in [`infra/`](infra/); day-to-day operations are
in [`docs/RUNBOOK.md`](docs/RUNBOOK.md). The hub also runs nightly age-encrypted
backups of all Pangolin state to S3, VPC Flow Logs + GuardDuty for network
visibility, and CrowdSec reading Traefik's access log (detection only, no
bouncer yet). See `infra/ansible/roles/backup` and the 2026-12-08 commit for
details.

### Newt (your connector)
A single lightweight container you run on your own network (a Raspberry Pi,
a spare VM, or right next to your NAS). It:
- Registers with the Hub using a Newt ID + secret (issued once, shown only once)
- Opens an **outbound** WireGuard tunnel to Gerbil — works from behind any
  NAT/firewall, no port forwarding needed
- Proxies only the specific local address(es)/port(s) the Hub tells it to

### Resources & access policies
From the Hub dashboard, the admin (me) defines **Resources** — e.g.
`backup.friendA.friendnet` → `192.168.x.x:22` (their NAS's SSH/SFTP) — and an
**access policy** for each: which identity/email can reach it, optionally with
2FA, PIN, or time-limited access. This is the key difference from a flat VPN:
granting someone a Resource does not expose anything else on your LAN.

## Data flow for a backup push

```
Your backup job  →  Newt (your box)  →  outbound WireGuard  →  Gerbil (Hub)
                                                                     │
                                                      Hub checks access policy
                                                                     │
                                            →  WireGuard  →  Friend's Newt  →  Friend's NAS
```

WireGuard encrypts the **transport**: everything between a Newt and Gerbil,
and between Gerbil and the other Newt, is encrypted in flight. It is **not**
end-to-end between the two Newt endpoints, and the Hub is not a blind relay —
Gerbil terminates each leg of the tunnel, so the Hub operator is in a position
to see plaintext traffic for any resource that isn't separately encrypted.

**Real end-to-end confidentiality is a client-side job, decided 2026-12-05
(see `IDEAS.md` §1.1):**
- Backups are encrypted on the **owner's** machine before they ever leave it,
  using **restic** (Michael's own hosts and the hub) or **Kopia** (the
  documented default for friends — GUI + built-in scheduling on Win/Mac/Linux).
  Either way the hub and the hosting friend only ever hold ciphertext.
- Each friend's backup target is a **chrooted SFTP-only account** on the
  hosting side — identical on the host regardless of which client tool the
  owner uses.
- Plain SFTP cannot enforce append-only (a chrooted user can still delete
  inside their own directory), so **host-side filesystem snapshots** (e.g. ZFS)
  are the actual ransomware-protection layer, not the transport encryption.

Traffic isn't decrypted/inspected by Traefik for raw TCP/WireGuard-proxied
resources — only HTTP(S) resources go through the reverse-proxy layer — but
that is a statement about Traefik, not about the Hub operator's access to a
resource's traffic in general.

## Threat model / what this protects against

- **A friend's home network getting compromised** doesn't expose your NAS —
  they only ever had a tunnel to the one Resource you granted them.
- **No open inbound ports** on any home router — nothing for an internet-wide
  scanner to find.
- **Centralized revocation** — if someone needs to be cut off, one click in
  the Hub dashboard kills their access immediately, no need to touch
  firewalls on either end.
- **Backup contents stay confidential even from the Hub and the hosting
  friend**, because they're encrypted client-side before upload (see above) —
  WireGuard alone would not give you this.
- **The Hub itself is a single point of trust for transport/metadata** — it's
  run and administered by me, sees connection metadata and any
  non-client-encrypted traffic. If you're not comfortable trusting my AWS
  account/hub for that, this isn't the right fit for you (the tradeoff vs. a
  fully peer-to-peer setup).

## Still open

Target template (one-click SFTP+snapshot resource per friend), key escrow for
the client-side encryption password, and retention/leaving policy are tracked
as open decisions in `IDEAS.md` — not yet built.

## Deployment reference

- Hub repo: https://github.com/fosrl/pangolin (AGPL-3, self-hosted Community Edition)
- Connector: https://github.com/fosrl/newt
- Hub stack: `docker-compose.yml` running `pangolin`, `gerbil`, `traefik` —
  see Pangolin's own docs for the manual install guide.
- This project's deployment code: [`infra/`](infra/) (Terraform + Ansible).
- Operations/runbook: [`docs/RUNBOOK.md`](docs/RUNBOOK.md).
