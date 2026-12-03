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

## Status

This is a personal project, currently being set up. Not affiliated with the
Pangolin/Fossorial project — we're just users of their open-source software
(AGPL-3 licensed).
