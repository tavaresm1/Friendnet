# Joining FriendNet

This is for friends who want to swap backups with me (or with each other,
once I've connected you).

## What you need

- Something always-on at home that can run Docker: a spare PC, a
  Raspberry Pi, a NAS with Docker support, or a small VM. It does **not**
  need to be the NAS itself — just something on the same network as it.
- The NAS/folder/share you want to expose as a backup target (and/or the
  space you want to back up *into*).
- No public IP, no router config, no port forwarding — none of that is
  needed on your end.

## Steps

1. **Ask me for an invite.** I'll create your account/Resource in the Hub
   dashboard and send you three things (shown only once, so save them):
   - The Hub endpoint: `https://hub.tavaresm.com`
   - A **Newt ID**
   - A **Newt secret**

2. **Run the Newt connector** on your box. Minimal `docker-compose.yml`:

   ```yaml
   services:
     newt:
       image: fosrl/newt
       container_name: newt
       restart: unless-stopped
       environment:
         - PANGOLIN_ENDPOINT=https://hub.tavaresm.com
         - NEWT_ID=<the ID I send you>
         - NEWT_SECRET=<the secret I send you>
   ```

   Then:
   ```bash
   docker compose up -d
   ```

   Within a few seconds your connector should show "Online" on my end — I'll
   confirm.

3. **Tell me the local address of your backup target** (e.g.
   `192.168.1.50:22` for SSH/SFTP, or an SMB/rsync endpoint) — I'll wire it up
   as a Resource and grant it access.

4. **Decide what you want from me.** Two independent things can be set up:
   - You → me: a Resource on my NAS that you can push backups to.
   - Me → you: a Resource on your NAS that I can push backups to.
   These don't have to be symmetric — it's fine to only do one direction.

5. **That's it.** From then on, your backup job just points at the Resource
   address I give you (something like an internal hostname/port reachable
   only through your Newt tunnel) instead of a raw IP.

## What you're NOT exposing

- Your home network's other devices — unreachable.
- Any other folder on your NAS besides the one Resource we agreed on.
- Nothing is reachable from the open internet directly; it only exists
  through the encrypted tunnel to the Hub.

## Leaving / revoking access

Just tell me, or stop the `newt` container on your end (`docker compose down`)
— either one disconnects you. I can also revoke your access from the Hub
dashboard instantly if needed, no changes required on your side.

## Troubleshooting

**Error: `unsupported protocol scheme ""` / `failed to get token`**

This means the `PANGOLIN_ENDPOINT` value is missing its `https://` prefix —
e.g. it was entered as just `hub.tavaresm.com` instead of
`https://hub.tavaresm.com`. Newt needs the *full URL*, not just the domain.
Fix the environment variable to include `https://` at the start and restart
the container. (This never reaches the Hub at all — it fails on your end
before any connection is attempted, so there's nothing for us to see or fix
on our side.)

## Questions / trust

The Hub (`hub.tavaresm.com`) is run and administered by me (Michael). It's
built on the open-source [Pangolin](https://github.com/fosrl/pangolin)
project (AGPL-3 licensed) — not a commercial service, not affiliated with
Tailscale, Pangolin/Fossorial, or anyone else. If you have questions about how
it works or want to see the config before joining, just ask.
