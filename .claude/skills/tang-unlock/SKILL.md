---
name: tang-unlock
description: Unattended LUKS unlock at boot with tang + clevis over the machine's initrd tailnet node. Use when onboarding a LUKS host to it (pinning its addresses, writing its clevis JWEs, setting tangUnlock.enable), when a boot sits at the passphrase prompt, when a "tang on <server>" ntfy alert arrives, or when a tang key must be rotated.
---

# Tang unlock

Modules: `common/boot/tang-server.nix` (+ `tang-gate.py`),
`common/boot/clevis-unlock.nix`. Transport: the `<host>-initrd` tailnet node
(`common/boot/initrd-tailscale.nix`, the `initrd-tailscale-unlock` skill).
Policy: `tag:initrd` in `tailscale/acl.hujson`.
Test: `nix build --no-link -L .#checks.x86_64-linux.tang-unlock`.

## How a boot unlocks

1. The initrd brings up its network and its `<host>-initrd` tailnet node.
2. `tang-gate-online` waits up to two minutes for two tang gates
   (`tangUnlock.threshold`) to answer `GET /adv`.
3. For each LUKS device `<name>`, `cryptsetup-clevis-<name>` runs
   `clevis decrypt < /etc/clevis/<name>.jwe` (the copy of
   `/secret/clevis/<name>.jwe`). The JWE is an sss policy, `t=2`, over the
   tang pins of the other machines, so two of them must each agree. clevis
   POSTs to `http://<tang tailnet ip>:7500/rec/<kid>` on each.
4. The gate (`tang-gate.py`) on the tang server looks the caller's tailnet
   address up in its pinned table (built from `remoteUnlock.tailscaleIP` and
   `tailscaleIP` in every `properties.nix`). A node's name plays no part: a
   node picks its own name, the control plane assigns its address. The gate
   then requires the node to still carry `tag:initrd`, requires the
   machine's own node to be a peer it knows, and **refuses if that node
   answers a `tailscale ping`**, directly or through a relay: an initrd
   asking to unlock a machine that is up is a clone or a replay. It serves
   only after three pings in a row time out (about 15 s per gate, per
   volume). Anything the gate cannot establish is a refusal. Every `/rec` produces an ntfy message on topic `luks-unlock`,
   served or refused.
5. If anything fails, `systemd-cryptsetup` falls back to its passphrase
   prompt, answered with `unlock_<host>` or at the console as before.

Tang servers: kif, s0 and fry (role `tang`). **An unlock always needs two
other machines**; a machine's own tang is never one of its shares.

| Booting | Shares (needs 2) | Consequence |
| --- | --- | --- |
| kif | s0, fry | both must be up |
| s0 | kif, fry | both must be up |
| fry | kif, s0 | both must be up |
| howl, zoidberg | kif, s0, fry | any two |

So a tang server that is down or locked stops the other two tang servers
from unlocking unattended, and when two of the three are down at once (a
power cut takes s0 and fry together) neither can come back by itself: unlock one with
`unlock_<host>`, the other then follows on its next boot. leela holds no
secrets and is not involved.

## Onboarding a host

The JWEs are initrd secrets, read on the target at bootloader install time:
a deploy with `tangUnlock.enable` and a JWE missing fails its bootloader
step. The tang servers must be deployed first (their keys are created on
first start).

### 1. Pin the addresses

The machine needs its `<host>-initrd` node (the `initrd-tailscale-unlock`
skill). In its `properties.nix`, `tailscaleIP` is the address of the
machine's own node and `remoteUnlock.tailscaleIP` the address of the initrd
node (`tailscale status` shows both). The gates only learn them when the
tang servers are redeployed.

### 2. Write one JWE per LUKS device

Fetch each tang advertisement out of band so the pin is bound to the real
server key, not to whatever answers the URL:

```bash
ssh kif curl -s http://127.0.0.1:7654/adv > kif.adv
ssh s0  curl -s http://127.0.0.1:7654/adv > s0.adv
ssh fry curl -s http://127.0.0.1:7654/adv > fry.adv
```

Then, for every name in the host's `boot.initrd.luks.devices`, encrypt the
LUKS passphrase of that volume (no trailing newline) on the target, with the
tang servers' `tailscaleIP`s. List every tang server **except the target
itself** and keep `"t": 2`:

```bash
mkdir -p /secret/clevis && chmod 700 /secret/clevis
printf '%s' "$PASSPHRASE" | clevis encrypt sss '{"t": 2, "pins": {"tang": [
  {"url": "http://<kif tailscaleIP>:7500", "adv": "kif.adv"},
  {"url": "http://<s0 tailscaleIP>:7500", "adv": "s0.adv"},
  {"url": "http://<fry tailscaleIP>:7500", "adv": "fry.adv"}]}}' \
  > /secret/clevis/<name>.jwe
chmod 600 /secret/clevis/*.jwe
```

The URLs must be the ones `tangUnlock.gates` evaluates to for that machine
(`nix eval .#nixosConfigurations.<host>.config.tangUnlock.gates`).

It cannot be test-decrypted from a running machine: the ACL blocks port 7500
for everything but `tag:initrd`, and the gate refuses a machine that is up.
The real test is the first boot; watch the `luks-unlock` topic and keep
`unlock_<host>` ready for the passphrase.

- Each LUKS volume has its own JWE, and every boot produces one `/rec`
  request and one ntfy message per volume from each of two tang servers.
- Never put a share in the policy that the machine holds itself (its own
  tang, `"tpm2": {}`): it would count as one of the two. zoidberg's TPM2
  JWE (`/secret/decrypt.jwe`) is replaced by the tang one, not combined
  with it.
- Nothing here adds or removes LUKS keyslots; the JWE wraps the existing
  passphrase.

### 3. Enable, deploy, reboot

Set `tangUnlock.enable = true;` in the machine's config, deploy with
`--boot`, reboot, watch `luks-unlock`. If the prompt appears anyway, unlock
with `unlock_<host>` and read
`journalctl -b -u tailscaled -u tang-gate-online -u 'cryptsetup-clevis-*'`
from the booted system (the initrd journal is flushed into it).

## Alerts

Topic `luks-unlock`, from the tang server that was asked:

- `tang on s0: served the initrd of kif (kif-initrd, 100.x.y.z)`: expected
  once per volume at every boot of kif.
- `tang on s0: REFUSED ...` (priority high) with the reason:
  - `<host> answers on the tailnet`: the initrd node of a machine that is
    up. A clone or replay of its `/boot`; treat as an incident and rotate
    (below). Right after a crash it can be a false positive, while the old
    node still answers for a moment.
  - `not the initrd node of any machine`: a node without a pinned address
    reached the gate, which the ACL should not allow.
  - `not tagged tag:initrd`, `the tailnet does not know this address`: the
    pinned address no longer belongs to the node that was enrolled.
  - `cannot tell whether <host> is up`: the tang server's own tailscaled is
    not running or does not list the machine, or `tailscale ping` printed
    something other than pongs or three timeouts (run
    `tailscale ping --until-direct=false -c 3 --timeout 5s <address>` on
    the tang server to see it); fix that, the gate will not guess.
  - `<host> is this machine, which is up`.

The initrd retries nothing; unlock with `unlock_<host>` and the next boot is
unattended again.

## Rotation

- **Initrd node compromised or `/boot` exposed**: delete `<host>-initrd` in
  the admin console, re-seed it, update `remoteUnlock.tailscaleIP` (a new
  node gets a new address), redeploy the tang servers and the machine. The
  JWEs need no change.
- **A tang server's keys**: `tangd` keeps its keys in `/var/lib/tang`
  (`tang-show-keys 7654` on the server). Rotating them
  (`$(nix build --no-link --print-out-paths nixpkgs#tang)/libexec/tangd-rotate-keys -d /var/lib/tang`)
  invalidates the `kid` in every JWE that pins that server: kif, s0 and fry
  then stop at the passphrase prompt and howl and zoidberg are down to
  exactly two shares until all JWEs are re-encrypted with the new
  advertisement. Rotate only after a suspected compromise of the server
  itself, and re-encrypt all JWEs the same day.
- **A LUKS passphrase**: change the keyslot as usual, then re-encrypt that
  volume's JWE (step 2) before the next reboot.

## Recovery

The passphrase over `unlock_<host>` or at the console always works; tang
only adds the unattended path. `/var/lib/tang` is the only state of a tang
server and is in no backup group: if it is lost, every JWE that pins that
server has to be re-encrypted (step 2), and until then it counts as a tang
server that is down (table above).
