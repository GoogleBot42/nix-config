# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Workflow

- Work in a git worktree for every change — never directly on the main checkout. If told to use a worktree and it fails, stop and report the failure; do not fall back to the main tree. Procedure and gotchas: the `worktree-workflow` skill.
- Finish every change by committing, pushing, and opening a Gitea PR — without being asked. Mechanics: the `git-forges` skill.
- When spawning subagents, prefer the cheaper Opus or Sonnet models (via the Agent tool's `model` parameter) wherever the task allows — searches, exploration, mechanical edits. Reserve the session's default model for work that genuinely needs it.
- When the user says "update" a machine or the config, they mean pull to tip of master and redeploy at the current pin — never touch `flake.lock` unless explicitly asked to update inputs.
- Before deploying to a remote machine, read the `deploy` skill — first-deploy rollback traps and smoke-test rules live there.
- LUKS machines are unlocked at boot over ssh to their `<host>-initrd` tailnet node; onboarding, the seeded state file and recovery: the `initrd-tailscale-unlock` skill.
- After substantial work, run the `reflect` skill to catch stale or missing guidance ("no changes needed" is the normal outcome).

## What This Is

A NixOS flake managing multiple machines. All machines import `/common` for shared config, and each machine has its own directory under `/machines/<hostname>/` with a `default.nix` (machine-specific config), `hardware-configuration.nix`, and `properties.nix` (metadata: hostnames, arch, roles, SSH keys).

## Common Commands

```bash
# Build a machine config (check for errors without deploying)
nix build .#nixosConfigurations.<hostname>.config.system.build.toplevel --no-link

# Deploy to local machine (user must run this themselves - requires privileges)
doas nixos-rebuild switch --flake .

# Deploy to a remote machine (boot-only, no activate)
deploy --remote-build --boot --debug-logs --skip-checks .#<hostname>

# Deploy to a remote machine (activate immediately)
deploy --remote-build --debug-logs --skip-checks .#<hostname>

# Update flake lockfile
make update-lockfile

# Update a single flake input
make update-input <input-name>

# View an agenix secret
make view-secret <secret-filename>

# Edit an agenix secret
make edit-secret <secret-filename>

# Rekey all secrets (after adding/removing machine age keys)
make rekey-secrets

# Rekey a single secret (after changing its recipients)
make rekey-secret <secret-filename>
```

## Architecture

### Machine Discovery (Auto-Registration)

Machines are **not** listed in `flake.nix`. Instead, `common/machine-info/default.nix` recursively scans `/machines/` for any `properties.nix` file and auto-registers that directory as a machine. To add a machine, create `machines/<name>/properties.nix` and `machines/<name>/default.nix`.

`properties.nix` returns a plain attrset (no NixOS module args) with: `hostNames`, `arch`, `systemRoles`, `hostKey`, `ageKey`, and optionally `userKeys`, `deployKeys`, `remoteUnlock`.

### Role System

Each machine declares `systemRoles` in its `properties.nix` (e.g., `["personal" "dns-challenge"]`). Roles drive conditional config:
- `config.thisMachine.hasRole.<role>` - boolean, used to conditionally enable features (e.g., `de.enable` for `personal` role)
- `config.machines.withRole.<role>` - list of hostnames with that role
- Roles also determine which machines can decrypt which agenix secrets (see `secrets/secrets.nix`)

### Secrets (agenix)

The encrypted `.age` files live in the private `nix-config-secrets` repo, consumed as the `secrets` flake input (`"${config.inputs.secrets}/<name>.age"`); it is readable without credentials, but only from the tailnet, like everything on git.neet.dev. `secrets/secrets.nix` in this repo maps each secret to the age recipients (by role) that can decrypt it: each machine's `ageKey` (the public half of `/etc/age/host-identity`, made with `age-keygen -pq`) plus the operator recipient in `common/machine-info/age.nix`, whose identity exists only in KeePassXC (entry URL `https://agenix.nix-config.internal`); the Makefile targets fetch it on demand through `agenix-keepassxc`, and KeePassXC asks for confirmation each time. SSH keys cannot be recipients: age refuses to mix them with post-quantum recipients in one file, and the ML-DSA host key is signature-only. The `make edit-secret` / `rekey-secret(s)` targets work in a checkout of the private repo (default: `nix-config-secrets` beside the main checkout), then commit and push there and bump the input in `flake.lock` — commit that lock change with the config change that needs it. After changing which machines have access, run `make rekey-secrets`.

### Sandboxed Workspaces

`common/sandboxed-workspace/` provides isolated dev environments. Three backends: `vm` (microvm/cloud-hypervisor), `container` (systemd-nspawn), `incus`. Workspaces are defined in machine `default.nix` files and their per-workspace config goes in `machines/<hostname>/workspaces/<name>.nix`. The base config (`base.nix`) handles networking, SSH, user setup, and Claude Code pre-configuration.

IP allocation convention: VMs `.10-.49`, containers `.50-.89`, incus `.90-.129` in `192.168.83.0/24`.

### Backups

`common/backups.nix` defines a `backup.group` option. Machines declare backup groups with paths; restic handles daily backups to Backblaze B2 with automatic ZFS/btrfs snapshot support. Each group gets a `restic_<group>` CLI wrapper for manual operations.

### Nixpkgs Patching

`flake.nix` applies patches from `/patches/` to nixpkgs before building (workaround for nix#3920).

### Boot Checks

`tests/boot.nix` boots every machine's real configuration in a QEMU guest on its own kernel (leela under emulation) and fails unless it reaches `multi-user.target` with sshd listening. The checks are `checks.x86_64-linux.boot-<hostname>`, so `nix flake check` runs them on every push and before the auto-update workflow pushes a new `flake.lock`. A guest has no bootloader, disk unlock, real filesystems, hardware or secrets (agenix secrets decrypt to a placeholder), so failed units are expected and ignored; only a boot that does not finish fails the check. When a machine needs a setting a guest cannot run with, override it in the `guest` module there, never by weakening the assertion.

```bash
nix build --no-link -L .#checks.x86_64-linux.boot-<hostname>
```

### Service Dashboard & Monitoring

When adding or removing a web-facing service, update both:
- **Gatus** (`common/server/gatus.nix`) — add/remove the endpoint monitor
- **Dashy** — add/remove the service entry from the dashboard config

The service inventory at `https://inventory.kif.neet.dev` (tailnet-only) needs no manual update: `inventory/` generates it from every machine's evaluated config, `dns/zones.nix` and `tailscale/acl.hujson`. Preview locally with `nix build .#service-inventory` and open `result/index.html`; `inventory.json` next to it is the same data for tooling.

### Key Conventions

- Uses `doas` instead of `sudo` everywhere
- Fish shell is the default user shell
- Home Manager is used for user-level config (`home/googlebot.nix`)
- `lib/default.nix` extends nixpkgs lib with custom utility functions (extends via `nixpkgs.lib.extend`)
- Overlays are in `/overlays/` and applied globally via `flake.nix`
- The Nix formatter for this project is `nixpkgs-fmt`
- Always use `--no-link` when running `nix build`
- Don't use `nix build --dry-run` unless you only need evaluation — it skips the actual build
- Avoid `2>&1` on nix commands — it can cause error output to be missed
- Never pipe deploy or other long-running commands through `tail`/`head`/`grep` — it masks failures and hides hangs; run them bare
- Code comments state standing constraints only — never migration history or how a value came to be; that belongs in commit messages
