{ inputs }:
final: prev:

{
  # Skip the upstream test suite: test_amd_pstate_upower is timing-sensitive
  # ("timed out waiting for ...") and intermittently fails on loaded CI
  # runners while the same derivation builds fine elsewhere.
  power-profiles-daemon = prev.power-profiles-daemon.overrideAttrs (old: {
    doCheck = false;
    # Later flags win in meson, overriding the package's -Dtests=true
    mesonFlags = (old.mesonFlags or [ ]) ++ [ "-Dtests=false" ];
  });

  # Skip the upstream test suite: upower's checkPhase runs the umockdev/dbusmock
  # integration tests via `meson test`, and ~two dozen of them hit the meson
  # per-test timeout on loaded CI runners (all TIMEOUT, none Fail), while the
  # same derivation builds fine elsewhere. doCheck = false skips the whole
  # checkPhase, including its preCheck/postCheck libupower-glib.so symlink dance.
  upower = prev.upower.overrideAttrs {
    doCheck = false;
    doInstallCheck = false;
  };

  # Skip the upstream test suite: the dynamiclauncher and notification
  # (test_sound_fd sound validator subprocess) integration tests fail in the
  # nix build sandbox on our builders.
  xdg-desktop-portal = prev.xdg-desktop-portal.overrideAttrs {
    doCheck = false;
  };

  # Vikunja's frontend suite imports the full app for each isolated test file.
  # Keep concurrency bounded so Vitest workers can complete their hard-coded
  # startup and shutdown handshakes on a loaded builder.
  vikunja = prev.vikunja.overrideAttrs (old: {
    frontend = old.frontend.overrideAttrs (frontendOld: {
      postPatch = (frontendOld.postPatch or "") + ''
        substituteInPlace src/views/tasks/TaskDetailView.test.ts \
          --replace-fail 'tasksRead: vi.fn(),' $'tasksRead: vi.fn(),\n\tprojectsRead: vi.fn(),'
      '';
      checkPhase = ''
        runHook preCheck
        pnpm run test:unit --run --maxWorkers=4 --hookTimeout=300000 --testTimeout=300000
        runHook postCheck
      '';
    });
  });


  # Retry on push failure to work around hyper connection pool race condition.
  # https://github.com/zhaofengli/attic/pull/246
  attic-client = prev.attic-client.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/attic-client-push-retry.patch
    ];
  });

  # Add a fixed zeroconf-port option to the Spotify Connect plugin so
  # discovery binds to a stable port that can be opened in the firewall. As of
  # MA 2.9.x the plugin drives go-librespot via a config.yml, so the option now
  # sets go-librespot's `zeroconf_port` key (0 = random) instead of a CLI flag.
  # Purpose: pinning the port lets it be allowed in the firewall, which stops
  # logRefusedConnections dmesg spam from the network-facing discovery listener.
  # The pinned values live in the MA UI per provider instance and must match the
  # ports opened in machines/storage/s0/home-automation.nix.
  music-assistant = prev.music-assistant.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/music-assistant-zeroconf-port.patch
    ];
    # Skip the upstream test suite: a different pair of its timing-sensitive
    # tests ("playback loop stalled" in the sendspin DSP alignment tests, the
    # pulse-capture crash-restart test) fails on each run in our build
    # sandbox on 2.10.8, while the other 13,000-odd pass.
    doCheck = false;
    doInstallCheck = false;
  });

  # 32-bit bpftool is built without large-file support, so its stat() fails
  # with EOVERFLOW on filesystems with 64-bit inode numbers (bcachefs on the
  # CI builder). The i686 NetworkManager in Steam's closure runs it at build
  # time to generate its CLAT BPF skeleton.
  bpftools = prev.bpftools.overrideAttrs (old: prev.lib.optionalAttrs prev.stdenv.hostPlatform.is32bit {
    env = (old.env or { }) // {
      NIX_CFLAGS_COMPILE = toString [ (old.env.NIX_CFLAGS_COMPILE or "") "-D_FILE_OFFSET_BITS=64" ];
    };
  });

  # Ignore stale Avahi pidfiles when resolvconf refreshes static DNS at boot.
  openresolv = prev.openresolv.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/openresolv-avahi-ignore-stale-pid.patch
    ];
  });

  # Let nginx-auth admit tagged nodes by an allowlist sent in the
  # Allowed-Tailscale-Tags header (every node in this tailnet is tagged), and
  # strip the FQDN trailing dot so the Expected-Tailnet check can match.
  tailscale-nginx-auth = prev.tailscale-nginx-auth.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/tailscale-nginx-auth-tags.patch
    ];
  });

  # Upgrading a filesystem with stripes to the 1.40 format must rebuild the
  # stripe backpointers and LRUs, but 1.40.2 compares the wrong version and
  # skips it. Applies to the kernel module too, which is built from this
  # source. Drop once upstream fixes sb_set_upgrade_extra.
  bcachefs-tools = prev.bcachefs-tools.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../patches/bcachefs-1.40-stripe-upgrade.patch ];
  });

  pgs = prev.callPackage ../pkgs/pgs { };

  # Subtitle generation and synchronisation for the media library.
  subgen = final.callPackage ../pkgs/subgen { };
  lapse = final.callPackage ../pkgs/lapse { };

  # ML-DSA-44/Ed25519 keys in the SSH agent integration: parsing so such a
  # key can be handed to ssh-agent, and generating one in the entry editor.
  # Upstream keepassxreboot/keepassxc#13522 at da6d9d1, milestone 2.8.1; drop
  # this once the pinned KeePassXC contains it. OpenSSH is on the test path
  # so the suite checks a generated key against ssh-keygen instead of
  # skipping that test.
  keepassxc = prev.keepassxc.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../patches/keepassxc-mldsa44-ed25519-agent-keys.patch ];
    nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ final.openssh ];
  });

  # Without strict-caller an empty allow list means everyone may call; with
  # it an empty list means nobody may. A non-empty list behaves the same
  # either way.
  git-credential-keepassxc = prev.git-credential-keepassxc.override {
    withStrictCaller = true;
  };

  agenix-keepassxc = final.callPackage ../pkgs/agenix-keepassxc {
    agenix = inputs.agenix.packages.${prev.stdenv.hostPlatform.system}.agenix;
  };

  # zigbee-herdsman saves database.db with fsync on the event loop. While the
  # filesystem is slow to flush, the process stops answering the coordinator,
  # which then resets with ERROR_EXCEEDED_MAXIMUM_ACK_TIMEOUT_COUNT and
  # Zigbee2MQTT exits. The patch moves the save off the event loop and makes
  # shutdown wait for it. herdsman arrives prebuilt from npm, so the patch
  # applies to the installed JavaScript; it fails the build when a herdsman
  # update changes that code, which is the moment to check upstream again.
  zigbee2mqtt = prev.zigbee2mqtt.overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      herdsman=("$out"/lib/node_modules/zigbee2mqtt/node_modules/.pnpm/zigbee-herdsman@*/node_modules/zigbee-herdsman)
      [ "''${#herdsman[@]}" = 1 ]
      patch -p1 -d "''${herdsman[0]}" < ${../patches/zigbee-herdsman-async-database-write.patch}
    '';
  });

  # Hindsight agent-memory server and web control plane, source-built by hindsight-nix.
  hindsight-api = inputs.hindsight-nix.packages.${prev.stdenv.hostPlatform.system}.hindsight-api;
  hindsight-control-plane = inputs.hindsight-nix.packages.${prev.stdenv.hostPlatform.system}.hindsight-control-plane;
}
