# FriendNet

A private, invite-only backup-sharing network between trusted friends — built on
[Pangolin](https://github.com/fosrl/pangolin), self-hosted at **hub.tavaresm.com**.

![FriendNet architecture](diagram.png)

## The idea, in one paragraph

Each of us keeps a NAS or backup server at home. FriendNet lets us send backups
to each other's NAS — e.g. "my offsite backup lives on my friend's server, and
theirs lives on mine" — without opening a single port on our home routers,
without everyone joining one big shared VPN/tailnet, and without exposing our
whole home network to each other. One small shared "Hub" (hosted on AWS,
reachable at `hub.tavaresm.com`) brokers the connections and access rules.
Access is granted per-resource (e.g. "Friend A can reach my backup share, and
nothing else on my network") and can be revoked instantly.

## Why not just use Tailscale?

Tailscale works great for one person's own devices, but a shared tailnet means
everyone on it can potentially see/reach everyone else's advertised routes —
it's an "all trust each other" model. FriendNet uses Pangolin's hub-and-spoke
model instead: each participant runs one lightweight connector (`Newt`)
that only phones home to the Hub, and the Hub admin (me) explicitly grants
each person access to specific resources only. No shared network, no blanket
trust — just the specific doors you're given a key to.

## How it works

1. **The Hub** — a small server I run on AWS at `hub.tavaresm.com`. It's the
   only thing with a public IP. It runs three containers: Pangolin
   (dashboard/API), Gerbil (WireGuard endpoint), and Traefik (TLS + reverse
   proxy).
2. **Your connector (Newt)** — a small Docker container you run on your own
   network. It makes an *outbound-only* WireGuard connection to the Hub — your
   router needs zero configuration, no port forwarding, no public IP.
3. **Resources** — I create a "Resource" in the Hub dashboard pointing at your
   shared backup target (e.g. your NAS's SFTP/rsync endpoint), and set who's
   allowed to reach it. You do the same for mine.
4. **Result** — I can push backups to your NAS, you can push backups to mine,
   and neither of us can see or reach anything else on each other's network.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the full technical breakdown, and
[JOINING.md](JOINING.md) for the steps to actually join.
Open design questions and planned work are in [IDEAS.md](IDEAS.md).

## Signing up

There are two signup paths — offering storage, and requesting storage. Both
start at the same place: **https://hub.tavaresm.com/storageadmin**.

### Offering storage (host)

1. Go to `hub.tavaresm.com/storageadmin` and fill out the offer form: what
   kind of storage you have (TrueNAS, Synology, QNAP, generic Linux/Docker,
   Windows, etc.), how much space you can give, and a max per requester.
2. Your offer is stored and shows up on the admin review page.
3. The admin (me) reviews and approves it.
4. On approval, a Pangolin site is created for you automatically, and you get
   a real email with your personal connect snippet (a single Docker command,
   or app-store/GUI steps if you're on TrueNAS/Synology/QNAP/Windows).
5. You run that snippet. It's an outbound-only connector (`Newt`) — no ports
   to open, nothing exposed on your network.
6. **(WIP)** Once you're connected, the admin manually matches you with a
   specific person requesting storage and grants them access to one folder
   on your box only (see §2.1 in [IDEAS.md](IDEAS.md)). The Pangolin-side
   mechanism for this (a scoped, private connection visible only to that one
   person) is built and tested, but there's no admin UI for it yet, and the
   actual SFTP account/container setup on your box is still manual
   instructions from the admin, not yet automated or emailed.

### Requesting storage (seeker)

1. **(WIP)** There's no signup form for this yet — for now, requesting
   storage means contacting the admin directly, who manually matches you to
   a connected host's offer.
2. **(WIP)** Once matched, you'd need to install a lightweight connector of
   your own (`Olm`, Pangolin's client-only connector) to reach the specific
   storage you were granted — the setup instructions and email for this
   don't exist yet.
3. **(WIP)** No tracking table or admin UI for grants (who's been matched to
   whom, how much space, status) exists yet — this is the next planned build.

## Status

This is a personal project, currently being set up. Not affiliated with the
Pangolin/Fossorial project — we're just users of their open-source software
(AGPL-3 licensed).
