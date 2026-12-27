---
name: update-flake
description: Update nix flake inputs to latest versions, fix build breakage from upstream changes, and build all NixOS machines. Use when the user wants to update nixpkgs, update flake inputs, upgrade packages, or refresh the flake lockfile.
---

# Update Flake

## Workflow

### 1. Update All Inputs

The flake tracks `nixos-unstable`. Update everything at once:

```bash
nix flake update
```

### 2. Check for Breakage and Fix

Build errors typically fall into these categories:

- **Patches failing to apply**: Check `patches/` directory. Rebase or remove patches if the upstream issue was fixed. `Reversed (or previously applied) patch detected` means the new pin already carries the change (in the source itself, or as a nixpkgs patch applied later in the same build), so drop the override rather than rebasing it.
- **Nextcloud version bump**: Check `common/server/nextcloud.nix` for the pinned version (e.g. `pkgs.nextcloud32`). If nixpkgs dropped the current version, upgrade by exactly ONE major version. Notify the user.
- **Removed/renamed packages or options**: Search nixpkgs history for migration guidance and apply fixes.
- **stateVersion changes**: If ANY change requires incrementing `system.stateVersion`, `home.stateVersion`, or data migration — STOP and ask the user. Do not proceed.

### 2b. Retire Overrides Upstream Has Caught Up With

Every entry in `overlays/` and `patches/` exists to work around something
upstream; its comment names the condition for removing it. After the update,
check each one against the new pin (version bumps, `meta.broken`, whether a
vendored source still has the bug, whether the upstream PR merged) and drop
the ones that are dead. Verify a removal from the built closure (`nix
path-info -r <toplevel> | grep <pkg>`), not from evaluation alone.

Do not judge a removal by comparing machine `drvPath`s before and after:
every toplevel embeds the repo (`self`) through the flake registry and the
workspace guests, so any content change in the repo changes all six. Compare
the affected package's `drvPath` instead, or inspect the build closure
(`nix-store -qR <toplevel.drv>`).

### 3. Build All Machines

See [references/machines.md](references/machines.md). Get the machine list,
then **evaluate every machine before building any of them** — an evaluation
error (a renamed package argument, a removed option) surfaces in a couple of
minutes per machine, whereas the same break found mid-build costs the hours
that `references/build-gotchas.md` documents:

```bash
nix eval .#nixosConfigurations --apply 'x: builtins.attrNames x' --json
nix eval --raw .#nixosConfigurations.<hostname>.config.system.build.toplevel.drvPath
```

Once all machines evaluate, build each:

```bash
nix build .#nixosConfigurations.<hostname>.config.system.build.toplevel --no-link
```

Fix any build failures before continuing. If a build/eval fails in a way
that looks environmental rather than a real breakage (aarch64 machines,
i686 leaf derivations), see [references/build-gotchas.md](references/build-gotchas.md)
before assuming the update itself is at fault.

### 4. Boot Every Machine

A build that succeeds says nothing about whether the result boots. Run the
boot checks (`tests/boot.nix`), which start each machine's configuration in a
QEMU guest on its own kernel and fail unless it reaches `multi-user.target`:

```bash
nix build --no-link -L --keep-going .#checks.x86_64-linux.boot-<hostname>
```

All six take about seven minutes together. A failure here is a machine that
would not come back from its next reboot: fix it before the update goes
anywhere, and never work around it by loosening the check.

### 5. Run CI's Checks on the CI Builder

Local builds are not enough: CI (`.gitea/scripts/build-and-cache.sh`) also
evaluates every check and package for all systems and builds every check, and
it builds through s0's nix-daemon, whose bcachefs build directory and load
expose failures fry never sees (32-bit EOVERFLOW on 64-bit inodes,
timing-sensitive test suites). Before reporting done, copy the flake to s0
and run that script there.

s0 has no swap, and running out of memory there takes down the whole machine,
not just the build. `--max-jobs` and `--cores` do not bound memory: the
customised Firefox is always built from source and its link step alone needs
more than 50 GB. Before starting, make sure that:

- no Gitea job is running (every push to `master` builds on s0 too):
  `curl -s 'https://git.neet.dev/api/v1/repos/zuckerberg/nix-config/actions/tasks?limit=3'`
- `systemctl show nix-daemon -p MemoryMax` on s0 is not `infinity`. If it is,
  ask the user before running anything there.

Run it detached so an SSH drop cannot kill it, with a stub `attic` first in
`PATH` so nothing is pushed to the cache:

```bash
nix flake archive --to ssh-ng://s0 .
src=$(nix flake metadata --json . | nix run nixpkgs#jq -- -r .path)
# on s0 (login shell is fish; write this locally and scp it):
#   mkdir -p ~/ci-stub; printf '#!/bin/sh\n' > ~/ci-stub/attic; chmod +x ~/ci-stub/attic
#   cd "$src"
#   NIX_CONFIG=$'max-jobs = 2\ncores = 6' ATTIC_ENDPOINT=x ATTIC_TOKEN=x \
#     PATH=~/ci-stub:$PATH bash .gitea/scripts/build-and-cache.sh
```

Rerun it on the final commit: the first run usually finds breakage, and the
fixes change the tree. Uncached builds (Firefox, kernels, the aarch64 machine
under binfmt) make a cold run take hours; the rerun is cheap because the
store keeps what passed.

`nix build --store ssh-ng://s0` is not a substitute: its connection drops
during long evaluations with `failed to start SSH connection`.

### 6. Summary

Report: inputs updated, fixes applied, nextcloud changes, and anything needing user attention.
