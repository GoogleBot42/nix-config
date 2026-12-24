---
name: initrd-tailscale-unlock
description: LUKS boot unlock over Tailscale - each LUKS machine runs a "<host>-initrd" tailnet node from its initrd so the unlock sshd is reachable from workstations. Use when onboarding a machine to it (seeding the node state, setting remoteUnlock.tailscaleHost), when unlocking a machine that sits at the passphrase prompt, when the initrd node does not come up, or when its state must be rotated.
---

# Boot unlock over Tailscale

Modules: `common/boot/initrd-tailscale.nix` (the node),
`common/boot/remote-luks-unlock.nix` (the sshd and passphrase agent).
Policy: `tag:initrd` in `tailscale/acl.hujson`.
Test: `nix build --no-link -L .#checks.x86_64-linux.initrd-tailscale-unlock`
(headscale tailnet, ssh into an initrd, clean hand-over to stage 2).

## How it works

The initrd starts networkd (DHCP or the machine's static config) and a
tailscaled of its own from the state file `/secret/tailscale-initrd.state`,
which the bootloader install appends to the initrd as a secret. That state is
an already enrolled node, `<host>-initrd`, tagged `tag:initrd`; the machine's
real node is a different identity and is not involved. The ACL lets
`tag:workstation` reach `tag:initrd` on tcp 22 and lets `tag:initrd` open
nothing, because the state file sits unencrypted in `/boot`.

Unlock from a workstation:

```bash
unlock-over-tailscale_<host>      # = ssh root@<host>-initrd
```

The login shell is `systemd-tty-ask-password-agent`; type the passphrase
once per prompt. No command can be run in the initrd over ssh. The initrd
sshd also still listens on the machine's ordinary addresses, so
`unlock_<host>` (LAN / clearnet) and `unlock-over-tor_<host>` keep working
and are the fallback when the node does not come up.

## Onboarding a machine

Order matters: the state file is read on the machine when the bootloader is
installed, so a deploy with `remoteUnlock.tailscaleHost` set and no state
file fails at that step. Seed first, then set the option.

1. `tag:initrd` must exist in the applied ACL (the ACL workflow applies
   `tailscale/acl.hujson` on push to master), or the enrolment below is
   refused.

2. Seed the node, as root on the machine, with a throwaway tailscaled that
   never touches the machine's own node:

   ```bash
   mkdir -p /secret && chmod 700 /secret
   tailscaled --state=/secret/tailscale-initrd.state --statedir=/tmp/ts-seed \
     --socket=/tmp/ts-seed.sock --tun=userspace-networking --port=0 &
   tailscale --socket=/tmp/ts-seed.sock up \
     --hostname=<host>-initrd --advertise-tags=tag:initrd \
     --netfilter-mode=off --accept-dns=false --accept-routes=false
   # open the login URL as the tag owner, then:
   tailscale --socket=/tmp/ts-seed.sock status   # <host>-initrd, no errors
   kill %1; rm -rf /tmp/ts-seed /tmp/ts-seed.sock
   chmod 600 /secret/tailscale-initrd.state
   ```

   The flags are saved as prefs inside the state file and the initrd starts
   tailscaled with nothing but that file, so they must be given here:
   the initrd has no iptables (`netfilter-mode=off`) and no resolver for
   MagicDNS to take over (`accept-dns=false`). In the admin console, check
   that `<host>-initrd` shows key expiry disabled (the default for a tagged
   node); an expired key is a boot nobody can reach over the tailnet.

3. In `machines/<host>/properties.nix`, set
   `remoteUnlock.tailscaleHost = "<host>-initrd";`. That alone turns the
   node on for the machine and gives every machine the known_hosts entry
   (the existing `remoteUnlock.hostKey`) and the `unlock-over-tailscale_`
   alias.

4. Deploy with `--boot`, reboot, and unlock with the alias. Have the
   fallback path ready for the first boot (LAN for fry and s0, the OVH KVM
   console or `unlock_kif` for kif).

The initrd needs working wired networking of its own. howl has none
configured in its initrd (no DHCP there, no driver for the USB adapter), so
it cannot be onboarded until that exists.

## When the node does not come up

Unlock by a fallback path, then read the initrd's journal from the booted
system: `journalctl -b -u tailscaled` shows the initrd unit's lines first.
Usual causes: no network in the initrd (NIC module missing from
`remoteLuksUnlock.kernelModules`, no DHCP answer), the node deleted from the
tailnet or its key expired (re-seed), a state file seeded without
`--netfilter-mode=off`.

`tailscale status` on a workstation lists `<host>-initrd` as offline whenever
the machine is booted normally; it is online only while the machine waits in
its initrd.

## Rotation

If `/boot` of a machine may have been read by someone else: delete
`<host>-initrd` in the admin console (the copied state then authenticates
nothing), seed again (step 2) and redeploy with `--boot`. The initrd ssh host
key lives in the same place and should be rotated with it.
