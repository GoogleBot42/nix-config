# Build/Eval Gotchas

## aarch64 machines build under emulation: slow, not broken

`common/pc/default.nix` registers `boot.binfmt.emulatedSystems =
[ "aarch64-linux" ]`, so on a `personal` machine (fry) the daemon runs
aarch64 derivations through qemu-user (`/run/binfmt/aarch64-linux`, visible
in `ls /proc/sys/fs/binfmt_misc/`). An aarch64 toplevel such as leela
therefore builds locally, but anything not in a binary cache (an overlay
override, a kernel module, a Rust package) compiles at emulation speed:
budget an order of magnitude longer than the same x86_64 build and run it
with `run_in_background`. A quiet build log with `/run/binfmt/aarch64-linux
... cargo|rustc|gcc` in `ps` is progress, not a hang. s0 (the CI builder)
registers the same emulator, so the CI run covers leela the same way.

Check the registration before relying on it (`ls /proc/sys/fs/binfmt_misc/`
must list `aarch64-linux`): on a host without it, `nix.conf`'s
`extra-platforms = aarch64-linux` alone makes the daemon *accept* the job
and then fail it.

`flake.nix`'s nixpkgs-patching mechanism can also force a real aarch64
*build* for pure evaluation. `nixpkgsFor` in `flake.nix` calls
`patchNixpkgs system` once per entry in `supportedSystems`
(`x86_64-linux` and `aarch64-linux`), and `patchNixpkgs` applies patches via
`nixpkgs.legacyPackages.${system}.applyPatches`, i.e. a `runCommand`-style
derivation built with *that target system's* stdenv. So for an
`aarch64-linux` machine, evaluating its config pulls in an
`aarch64-linux` `applyPatches` derivation, which is import-from-derivation
— evaluation itself blocks on building that derivation (under emulation,
a full nixpkgs tree copy). While `nixpkgsPatches` in `flake.nix` is `[ ]`,
the `if nixpkgsPatches == [ ] then nixpkgs else patchNixpkgs system` branch
skips this; check `flake.nix` before relying on that.

**Workaround for eval-only checks without emulation** (e.g. rendering a machine's config to
inspect an option value, sanity-checking a refactor): in a scratch git
worktree, temporarily change the machine's `arch` in its `properties.nix`
and any `nixpkgs.hostPlatform` setting to `x86_64-linux`, run the
evaluation you need against that worktree, then discard the worktree.

```bash
git worktree add <scratchpad>/scratch-eval-<hostname> <branch>
cd <scratchpad>/scratch-eval-<hostname>
# edit machines/<hostname>/properties.nix: arch = "x86_64-linux";
# edit any nixpkgs.hostPlatform = "aarch64-linux"; to "x86_64-linux"; if present
nix eval .#nixosConfigurations.<hostname>.config.<option> --json
cd -
git worktree remove --force <scratchpad>/scratch-eval-<hostname>
```

**Warning:** this only produces an x86_64-shaped evaluation of the
machine. It does not verify anything about the real aarch64 build — option
defaults, package selection, and conditionals can all differ by
`hostPlatform.system`. Never present output from this workaround as
verified for the actual aarch64 target; use it only to sanity-check things
that are provably architecture-independent (e.g. a string value computed
from non-platform-dependent inputs), and say so explicitly when reporting
results.

## i686/32-bit leaf derivations (e.g. Steam FHS envs)

The nix daemon's `extra-platforms` does not include `i686-linux` — verify
the current value before assuming otherwise:

```bash
nix config show extra-platforms
# or: grep extra-platforms /etc/nix/nix.conf
```

`googlebot` is listed in `trusted-users` (`nix.conf`), though, so it can
override `extra-platforms` per-invocation. For a 32-bit derivation that
isn't in the upstream binary cache — which happens for anything under the
patched nixpkgs tree, since patching shifts store-path hashes and upstream
caches miss — build it directly with:

```bash
nix build --extra-platforms i686-linux .#<attr> --no-link
```

This works because the daemon executes i686-linux code directly on an
x86_64-linux host (no emulation needed, just a permissive platform
allowlist), and a trusted user is allowed to widen `extra-platforms` for
the invocation.

## Expected long local builds (not regressions)

Run `nix flake update` and every machine build with `run_in_background` —
the update alone can exceed the Bash tool's 10-minute foreground timeout
while unpacking inputs, and the builds below take hours.

- **Every `personal` machine rebuilds Firefox from source on every update.**
  `common/pc/firefox.nix` overrides `firefox-unwrapped` with non-default
  privacy flags, so the result is never in cache.nixos.org, and the build is
  PGO (two compile passes plus an xvfb profiling run) — about 1.5 hours on
  this workspace. fry, howl and zoidberg all share the one derivation, so
  whichever is built first absorbs the cost and the rest finish in minutes;
  a later machine sitting on the first one's lock is not a hang.
- **s0's Samba is built without CephFS** (`common/server/samba.nix`). The
  default `sambaFull` pulls in ceph, which builds from source here along with
  its uncached `python312` closure and fails often; keep `enableCephFS = false`.
- **fry, howl and zoidberg need `--extra-platforms i686-linux`** (see above):
  Steam's FHS env pulls in i686 `openresolv`, which our overlay patches, so
  it is never in the upstream cache.

## Scoping Python test-skip overrides

When a locally-built Python package fails its tests, do NOT skip them via a
global `pythonPackagesExtensions` entry. Many test-only packages
(`inline-snapshot` is a check input of `pydantic`) sit in the closure of
widely cached libraries, so a global override changes their store paths on
every interpreter, invalidates the upstream cache for the whole downstream
set, and surfaces a cascade of unrelated local test failures. Scope the
override to the interpreter that is actually uncached instead:

```nix
python312 = prev.python312.override {
  packageOverrides = pyfinal: pyprev: { <pkg> = pyprev.<pkg>.overridePythonAttrs (...); };
};
```

Verify the scope before rebuilding: the default interpreter's `pydantic`
`outPath` must be unchanged and still return 200 from
`https://cache.nixos.org/<hash>.narinfo`.
