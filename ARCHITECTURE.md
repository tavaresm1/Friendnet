# Architecture

## Components

### The Hub (hub.tavaresm.com)
Runs on a small AWS EC2 instance with a static Elastic IP, DNS pointed at it.
Three containers, via Docker Compose:

| Container | Role |
|---|---|
| **Pangolin** | Dashboard, API, user/access management, issues session tokens to connectors |
| **Gerbil** | Owns the WireGuard interface; brings up/down tunnels to each connector |
| **Traefik** | Terminates TLS (auto Let's Encrypt certs), reverse-proxies HTTP(S) resources |

Only the Hub has a public IP and open ports (443/tcp, 80/tcp, 51820/udp,
21820/udp). No participant's home network needs any inbound port open.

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

All traffic is WireGuard-encrypted end to end between the two Newt endpoints;
the Hub only knows about control messages and connection metadata, not the
backup contents themselves (traffic isn't decrypted/inspected by Traefik for
raw TCP/WireGuard-proxied resources — only HTTP(S) resources go through the
reverse proxy layer).

## Threat model / what this protects against

- **A friend's home network getting compromised** doesn't expose your NAS —
  they only ever had a tunnel to the one Resource you granted them.
- **No open inbound ports** on any home router — nothing for an internet-wide
  scanner to find.
- **Centralized revocation** — if someone needs to be cut off, one click in
  the Hub dashboard kills their access immediately, no need to touch
  firewalls on either end.
- **The Hub itself is a single point of trust** — it's run and administered
  by me. If you're not comfortable trusting my AWS account/hub, this isn't
  the right fit for you (this is the tradeoff vs. a fully peer-to-peer setup).

## Deployment reference

- Hub repo: https://github.com/fosrl/pangolin (AGPL-3, self-hosted Community Edition)
- Connector: https://github.com/fosrl/newt
- Hub stack: `docker-compose.yml` running `pangolin`, `gerbil`, `traefik` —
  see Pangolin's own docs for the manual install guide.
