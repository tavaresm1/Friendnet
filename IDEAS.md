# FriendNet: ideas to flesh out

Working list for review. Each item says what the problem is, what's proposed, and
what still needs deciding. Nothing here is built yet. Comment on the PR, or edit
directly.

**Status at time of writing (2026-12-03):** design docs only. The hub is not
deployed: `hub.tavaresm.com` has no DNS record yet.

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

**To decide.** One tool for everyone, or allow both? (restic: simplest CLI,
huge ecosystem. Kopia: has a GUI, which matters for less technical friends.)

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

### 3.2 Hub hardening (P1)
- Admin login with 2FA; no shared admin accounts.
- Security group: only 80/443 TCP and the WireGuard UDP ports.
- OS auto security updates; SSH only over Tailscale.
- Pangolin database backed up nightly (encrypted) to S3.

### 3.3 Hub outage behavior (P2)
**Problem.** The hub is a single point of failure: if it's down, connections
can't be set up and relayed traffic stops.

**Proposal.** Accept it (backups simply retry next night), but monitor it:
Uptime Kuma on mon-aws plus a push alert, and a documented rebuild-from-backup
procedure.

---

## 4. Joining, leaving and day-to-day

### 4.1 Onboarding flow (P2)
**Proposal.** Reuse what works for the Tav-Archive signup: an invite list, a
signup/onboarding page, a welcome email with step-by-step instructions, and push
alerts to Michael when someone joins or connects.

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

1. Decide 1.1 (tool), 1.5 (escrow), 2.1 (target template), 3.1 (hub size/cost).
2. Fix ARCHITECTURE.md (1.2) and write ENCRYPTION.md (1.1, 1.3-1.6).
3. Deploy and harden the hub (3.1, 3.2) and its monitoring (3.3).
4. Prototype with one pair: restic -> SFTP-only account + snapshots on Archive,
   through a Pangolin resource, and confirm the hub only ever sees ciphertext.
5. Update JOINING.md, then onboard the first friend.
