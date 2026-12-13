# FriendNet: ideas to flesh out

Working list for review. Each item says what the problem is, what's proposed, and
what still needs deciding. Nothing here is built yet. Comment on the PR, or edit
directly.

**Status at time of writing (2026-12-03):** design docs only. The hub is not
deployed: `hub.tavaresm.com` has no DNS record yet.

**Update (2026-12-05):** the hub *is* deployed (2026-12-04) — see 3.1. Item 1.1
is decided. As of 2026-12-05 the hub is also *down*: EC2 reports the instance
status check as `impaired`, its Tailscale agent has been offline ~17h and
ports 80/443 do not answer. Recovery is pending.

Priority key: **P1** = needed before anyone's real backups go over FriendNet,
**P2** = needed soon after, **P3** = nice to have.

---

## 1. Security and privacy

### 1.1 End-to-end encryption of backups (P1)
**Problem.** Pangolin's WireGuard tunnels are not end-to-end in the sense that
matters. For public resources (HTTP, raw TCP/UDP on hub ports) the tunnel ends
on the hub, and Traefik terminates TLS for HTTP resources. Private resources via
the Olm client try a direct peer-to-peer connection but fall back to relaying
through the hub, and the hub hands out every key and peer list either way. A
compromised hub (or its admin) could read or intercept traffic.

**Proposal.** Encrypt at the source, before data leaves the owner's machine:
- Standardize on **restic** or **Kopia**. Both always encrypt; the key never
  leaves the owner's computer. Hosts and the hub only ever see ciphertext.
- Treat Pangolin as access control and "no open ports", not as the privacy layer.

**DECIDED (2026-12-05): allow both.** The target spec is standardized, the client
is not. Because every target is a chrooted SFTP account (1.3, 2.1), the host side
is byte-identical for both tools, so supporting two clients costs documentation
effort and nothing else.

- **Kopia is the documented default for friends.** It has an official GUI
  (KopiaUI, Windows/Mac/Linux) plus built-in scheduling, retention and automatic
  maintenance. That is what keeps a non-technical friend's backup still running
  in six months, which is the failure mode that actually sinks this project.
- **restic is the default for Michael's own hosts and the hub.** Single binary,
  packaged in Debian, scriptable from Semaphore/Ansible like the rest of the
  homelab. Much lighter (~135MB RAM per run vs ~440MB; 34MB cache vs 114MB) and
  far faster at the integrity checks and restore tests 4.3 depends on — a full
  read-everything `check` measured 54s against Kopia's 6m27s on the same data.
- Neither tool is chosen for ransomware resistance; see the note below.

**Consequence: append-only is not available to either tool here.** Plain SFTP
cannot enforce it — a chrooted user can still delete files inside their own
directory. Host-side ZFS snapshots (2.2) are therefore the real protection layer,
and they are strictly stronger, since they sit outside the friend's credential
entirely. If append-only is wanted later it means restic + `rest-server` with TLS
terminating on the host, published as a raw TCP Pangolin resource (permitted by
1.3, and it brings `--private-repos` and `--max-size` which overlap with 2.1).
Treat that as P2, not P1.

**Mandatory for Kopia users:** Kopia ships with compression **off** for file
content — only metadata is compressed. A fresh repo stores data raw (355MB vs
224MB for the same source in one benchmark). JOINING.md must require
`kopia policy set --global --compression=zstd` at setup, or friends silently burn
each other's quota (see 2.3).

Versions checked 2026-12-05: restic 0.19.1, Kopia 0.23.1.

### 1.2 Fix the transport claim in ARCHITECTURE.md (P1)
**Problem.** ARCHITECTURE.md says traffic is "WireGuard-encrypted end to end
between the two Newt endpoints" and the hub only sees control messages. That's
not accurate (see 1.1).

**Proposal.** Rewrite the "Data flow" and "Threat model" sections to say what
the hub can and can't see, and point to the encryption rules.

### 1.3 Encrypted protocol that ends at the host, not the hub (P1)
**Proposal.**
- Backup target protocol is **SFTP** (works with restic, Kopia, Duplicati, Arq),
  or restic `rest-server` behind TLS that terminates on the host.
- **Never** carry SMB, NFS or rsync-daemon over FriendNet, and never expose a
  backup target as a Pangolin **HTTP** resource (TLS would end at the hub).

### 1.4 Verify identities out of band (P1)
**Problem.** If the hub is compromised it could try to sit in the middle of the
SFTP/TLS connection.

**Proposal.** When pairing, the two people exchange the target's SSH host-key
fingerprint (or TLS cert fingerprint) over a separate channel, such as a text
message. Clients pin it. JOINING.md gets a "check the fingerprint" step.

### 1.5 Key management and recovery (P1)
**Problem.** Losing the restic/Kopia password means the backup is gone forever.

**Proposal.** Each person stores it in a password manager plus a paper copy at
home. Michael does **not** hold anyone's key by default.

**To decide.** Offer optional escrow (e.g. the key sealed in an envelope with a
family member), or keep it strictly "your key, your problem"?

**Note, now that 1.1 allows both tools, escrow cannot be a symmetric policy:**
- **restic** supports several passwords per repository (`restic key add`,
  `key remove`). An escrow key can be added and later revoked without ever
  sharing the owner's primary password. Escrow is a non-event.
- **Kopia** allows exactly one password per repository. "Escrow" there means
  handing someone the actual working password, with no revocation short of
  re-creating the repository.

So if escrow is offered, it is clean for restic users and a meaningfully worse
tradeoff for Kopia users. Either accept the asymmetry and document it, or offer
escrow only to restic users.

### 1.6 What encryption doesn't hide (P2)
Document honestly: the host sees how much you store and when you back up; the
hub sees who connects to whom and when. Nobody sees file names or contents.

---

## 2. Backup target design (on each host)

### 2.1 Standard per-friend target (P1)
**Proposal.** On each host, one SFTP-only account per friend, locked (chroot) to
one folder or dataset, with a quota. No shell, no access to anything else.
- TrueNAS hosts: one dataset per friend under a `friendnet/` parent, quota on
  the dataset, SFTP via the SSH service with a chrooted user.
- Non-TrueNAS hosts: an `atmoz/sftp`-style container next to Newt.

**To decide.** Should a template / script ship in this repo so every host sets it
up the same way?

### 2.2 Protection against deleted or ransomwared backups (P1)
**Problem.** If a friend's PC is compromised, the attacker can use that backup
login to delete the backups on the host. Encryption doesn't stop deletion.

**Proposal.** The **host** takes automatic snapshots of each friend's folder
(e.g. daily, keep 30). The friend's login can't touch snapshots. Optional extra:
restic `rest-server --append-only`.

**To decide.** Snapshot retention, and whether snapshots count against quota.

### 2.3 Quotas and fairness (P2)
**Problem.** Backup swapping only works if it feels fair.

**Proposal.** Default to reciprocal space: host for me what I host for you,
within reason. A small table in the repo (or on the hub dashboard) shows who
hosts what for whom, and how much.

### 2.4 Initial seeding (P2)
**Problem.** A first backup of a few TB over a home upload link can take weeks.

**Proposal.** Allow "sneakernet" seeding: copy the encrypted repository to a USB
drive locally, hand it over, then continue incrementally over FriendNet. Safe
because the data is already encrypted.

### 2.5 Bandwidth etiquette (P2)
**Proposal.** Default backup windows overnight, and upload rate limits in the
client (restic `--limit-upload`, Kopia upload throttle), so backups don't eat the
host's or the sender's home connection.

---

## 3. The hub

### 3.1 Deploy the hub (P1)
**Proposal.** Small EC2 instance in us-east-1 with an Elastic IP, DNS
`hub.tavaresm.com`, Pangolin + Gerbil + Traefik via Docker Compose, managed from
tav-control with Ansible/Terraform like the rest of the homelab. Pin Pangolin
versions; upgrade on purpose, not automatically.

**To decide.** Instance size and monthly cost ceiling; whether the hub shares
the existing `mon-aws` box or gets its own.

**DONE (2026-12-04).** Its own box, not shared with `mon-aws`: AWS EC2
`friendnet-hub`, t4g.micro in us-east-1 with an Elastic IP, DNS
`hub.tavaresm.com`, real Let's Encrypt cert, Pangolin + Gerbil + Traefik via the
official installer at `/opt/pangolin` (sqlite; no redis/crowdsec/maxmind). Org
`Tav-Net`. SSH is Tailscale-only; the security group opens only 80/443 TCP and
51820/21820 UDP.

**Open question raised by the 2026-12-05 outage:** t4g.micro is 1GB RAM running
Docker + Pangolin + Gerbil + Traefik. If the cause turns out to be OOM, revisit
the instance size.

### 3.2 Hub hardening (P1)
- Admin login with 2FA; no shared admin accounts.
- Security group: only 80/443 TCP and the WireGuard UDP ports.
- OS auto security updates; SSH only over Tailscale.
- Pangolin database backed up nightly (encrypted) to S3.

**Status 2026-12-05.** All of this is now codified in `infra/` (Terraform for
AWS, Ansible for the host) so tav-control can re-converge or rebuild the hub.
- Done: security group is already minimal and verified; SSH is Tailscale-only
  with AWS SSM as the fallback door; `unattended-upgrades` is installed and
  enabled; **nightly age-encrypted backup of all Pangolin state to S3** with
  the private key held offline, `PutObject`-only IAM, bucket versioning and a
  post-upload verification step.
- Done, and the direct fix for the outage: a 2 GB swapfile, container memory
  limits that are actually *below* host RAM (the old 2g limit on a 1 GiB host
  could never bind), Docker log rotation, and `fwupd` + `udisks2` masked —
  those two services were what invoked the OOM killer.
- **Still outstanding: admin 2FA.** Nothing in the automation can set this; it
  is a click in the Pangolin dashboard and should happen before any friend has
  an account.

### 3.3 Hub outage behavior (P2)
**Problem.** The hub is a single point of failure: if it's down, connections
can't be set up and relayed traffic stops.

**Proposal.** Accept it (backups simply retry next night), but monitor it:
Uptime Kuma on mon-aws plus a push alert, and a documented rebuild-from-backup
procedure.

**Partly built (2026-12-05).** The 2026-12-04 outage ran for 17 hours
unnoticed, which made this the most expensive open item in the list. Now in
place via `infra/terraform`: three CloudWatch alarms on the hub
(`StatusCheckFailed_Instance`, `StatusCheckFailed_System`, and a `NetworkOut`
near-zero alarm that catches "instance looks healthy but stopped serving"), all
firing to the existing SNS topic already subscribed to Michael's email. These
live inside AWS, so unlike a check at home they cannot fail in the same
breath as the thing they watch. Rebuild-from-backup is written up in
`docs/RUNBOOK.md`. **Still outstanding:** the external Uptime Kuma monitor on
mon-aws — Uptime Kuma has no clean REST API for creating monitors, so it
remains a manual click.

### 3.4 Hub database: SQLite is not a supported production backend (P2)
**Problem.** The hub runs SQLite, because that is what the official installer
chose. Pangolin's own documentation classifies SQLite as "Development or CI
only. Not recommended for production", with PostgreSQL as the production path.
The database is currently 1.2 MB — orgs, users, sites, resources, targets — so
this is about vendor support and write concurrency, not scale.

**Proposal.** Migrate to PostgreSQL *before* real friends onboard, not after.
Two viable options, both keeping the database in-region:
- A `postgres:18` container on the hub itself. Pangolin's installer already
  supports this and its compose template includes the service. On a 2 GiB
  t4g.small this is tight; it argues for t4g.medium (4 GiB, ~$24.53/mo).
- RDS `db.t4g.micro` in us-east-1, roughly $13/mo, managed backups included.

**Rejected: reaching back to the Postgres on tav-memory over Tailscale.** It
works — tested 2026-12-05, 16 ms, direct connection, no subnet router needed —
but it was rejected on two grounds. First, it inverts the threat model: 1.1
treats the hub as semi-untrusted, and the hub is the most exposed machine we
own, so giving it credentialed database access into the home LAN turns a hub
compromise into a foothold on tav-memory. Second, it inverts the availability
model: the hub exists so friends do not depend on Michael's house being up, and
a database at home makes the hub depend on home ISP, home power, Proxmox and
one more VM.

**The real gap is not the engine, it is the backup.** As of 2026-12-05 there is
now a nightly age-encrypted backup of all Pangolin state to S3
(`infra/ansible/roles/backup`), which is what would actually have cost us the
hub. Postgres can follow at leisure.

**To decide.** Postgres on the hub (and resize to t4g.medium), or RDS?

---

## 4. Joining, leaving and day-to-day

### 4.1 Onboarding flow (P2)
**Proposal.** Reuse what works for the Tav-Archive signup: an invite list, a
signup/onboarding page, a welcome email with step-by-step instructions, and push
alerts to Michael when someone joins or connects.

**Built 2026-12-13 (host/offer side only):** `hub.tavaresm.com/storageadmin` -
public signup form (storage type, total capacity, max per requester), admin
review at `/storageadmin/admin` (token-gated). On approve, it calls Pangolin's
Integration API to create a real Site and hands back a ready-to-send,
OS-specific install snippet (TrueNAS/Synology/QNAP/generic Linux/Windows).
Code in `apps/storageadmin`, deployed by `infra/ansible/roles/storageadmin`.
Verified live end-to-end with a real Pangolin site creation.

**Still open:**
- The **seeker side** (someone asking to receive storage) - not built yet.
- **Matching** seekers to offers - manual for now by design (small friend
  group), no algorithm needed yet.
- Pangolin's Integration API key as currently scoped (dashboard-created) has
  createSite/getSite but not deleteSite (confirmed via a live 401) - correct
  least-privilege, but cleanup of mistaken test sites is manual via the
  dashboard.
- This onboards a friend onto FriendNet (Newt/Pangolin connectivity) but does
  **not** set up the actual SFTP backup target on their box - that's 2.1,
  still unbuilt, and is the real remaining prerequisite before anyone's real
  backups can flow.

**Fixed 2026-12-13:** connect instructions now email automatically on
approve (was: admin had to copy/paste them to the friend by hand). Routes
through a new `/newuser/relay-mail` endpoint on tav-control
(tav-web-control repo) since friendnet-hub has no other way to send real
mail - it deliberately has zero home-LAN reach (3.4's threat model), so this
required one narrow, tested Tailscale ACL exception: `tag:friendhub` may
reach `tag:control:443` ONLY, auth'd separately by its own bearer token
(`relay_token`, must match on both ends, never in git).

### 4.2 Friends without Docker (P2)
**Problem.** JOINING.md assumes an always-on Docker box.

**Proposal.** Document the Newt binary for Windows/Mac/Linux, and the Olm client
for laptops that only *send* backups (no hosting).

### 4.3 Is my backup actually working? (P2)
**Proposal.** A small per-friend health check: "last backup seen" on each host,
alert the owner (and optionally the host) when it's more than N days old. Plus a
scheduled `restic check` / Kopia verify, and a twice-yearly real restore test.

### 4.4 Leaving FriendNet (P2)
**To decide.** When someone leaves, how long does the host keep their (encrypted)
data before deleting it? Proposal: 30 days, with an email reminder, so a friend
who left by accident can still get their data back.

### 4.5 House rules (P3)
A short, plain "what to expect" page: no uptime promise, what hosts can and can't
see, nothing illegal, how to ask for more space, how to leave.

---

## 5. Relationship to Tav-Archive friend shares

### 5.1 Two systems or one? (P2)
**Today.** Anthony, Shantanu and Jack are invited to Tav-Archive shares over
Michael's Tailscale (SMB, one-way: they back up to Michael).

**To decide.**
- Keep Tav-Archive shares as the "easy, one-way" option and FriendNet as the
  "swap backups, everyone hosts" option?
- Or move everyone to FriendNet once it's live and retire the Tailscale friends
  group?
- Either way, Tav-Archive friend shares should adopt 1.1 and 2.2 (client-side
  encryption is already recommended there; host-side snapshots are not set up
  yet).

---

## Suggested order

1. ~~Decide 1.1 (tool)~~ — decided 2026-12-05: allow both, Kopia default for
   friends, restic for Michael's hosts. Still to decide: 1.5 (escrow),
   2.1 (target template), 2.2 (snapshot retention), 4.4 (leaving window),
   5.1 (one system or two).
2. ~~Fix ARCHITECTURE.md (1.2)~~ — corrected 2026-12-09: it no longer claims
   WireGuard end-to-end; it now documents the real design (client-side
   restic/Kopia encryption, chrooted SFTP targets, host-side snapshots).
   ENCRYPTION.md itself (1.1, 1.3-1.6 detail) is still to write.
3. ~~Deploy and harden the hub (3.1)~~ — hub deployed 2026-12-04 at
   hub.tavaresm.com. Hardening (3.2) and monitoring (3.3) still outstanding.
4. Prototype with one pair: restic -> SFTP-only account + snapshots on Archive,
   through a Pangolin resource, and confirm the hub only ever sees ciphertext.
5. Update JOINING.md, then onboard the first friend.
