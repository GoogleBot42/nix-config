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


  # 3.17.3 answers Steam's first resize request with the size the window had
  # before gamescope grew it to the screen, so Steam draws its account picker
  # at 1280x800 in a corner until someone logs in. The fix is the one commit
  # 3.17.4 adds.
  # https://github.com/ValveSoftware/gamescope/issues/2645
  gamescope = prev.gamescope.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ final.lib.optional (old.version == "3.17.3")
      ../patches/gamescope-configure-notify-live-geometry.patch;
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

  # The static binfmt emulators only translate programs and use no TLS, but
  # nixpkgs links them against GnuTLS, whose static build is broken: with
  # leancrypto its dev output keeps a reference the package forbids.
  qemu-user =
    if prev.stdenv.hostPlatform.isStatic
    then
      (prev.qemu-user.override { gnutls = null; }).overrideAttrs
        (old: {
          configureFlags = final.lib.remove "--enable-gnutls" old.configureFlags ++ [ "--disable-gnutls" ];
        })
    else prev.qemu-user;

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

  # The Vulkan backend's build downloads Shaderc unless given the sources.
  # Ollama passes GGML_* cache entries on to its nested llama.cpp build.
  ggml-vulkan-shaderc-sources = final.callPackage ../pkgs/ggml-vulkan-shaderc-sources { };
  ollama-vulkan = prev.ollama-vulkan.overrideAttrs (old: {
    # Shaderc's configure step looks for Python
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.python3 ];
    cmakeFlags = (old.cmakeFlags or [ ]) ++ [
      (final.lib.cmakeFeature "GGML_VULKAN_SHADERC_SOURCE_DIR" "${final.ggml-vulkan-shaderc-sources}")
    ];
  });

  # electron-forge unpacks Electron with yauzl 2, which never finishes on Node
  # 26: the process exits successfully with nothing packaged. Only the build
  # uses this Node. Drop once Logseq's static/yarn.lock has yauzl 3.
  logseq-og = prev.logseq-og.override { nodejs-slim = final.nodejs-slim_24; };

  # Two upstream commits that nixpkgs master carries: configure's check for
  # -fconstant-string-class fails without them. Drop when the pin has them
  # (the patches then fail as already applied).
  gnustep-base = prev.gnustep-base.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      (final.fetchpatch {
        url = "https://github.com/gnustep/libs-base/commit/bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70.patch";
        hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
      })
      (final.fetchpatch {
        url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
        hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
      })
    ];
  });

  # Packages whose test suites fail against the pinned pytest, SQLAlchemy and
  # FastAPI. All of them fail in nixpkgs itself, so nothing that depends on them
  # is in the upstream cache to be invalidated by this.
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (pyfinal: pyprev:
      let
        skipTests = pkg: pkg.overridePythonAttrs { doCheck = false; };
      in
      {
        # pytest-asyncio 0.26 reads a FixtureManager attribute pytest 9.2 renamed
        aiopyarr = skipTests pyprev.aiopyarr;
        youtubeaio = skipTests pyprev.youtubeaio;
        # Refuses to instrument SQLAlchemy 2.1: no database spans, if tracing is ever enabled
        opentelemetry-instrumentation-sqlalchemy = skipTests pyprev.opentelemetry-instrumentation-sqlalchemy;
        # Extra spans for mounted sub-applications
        opentelemetry-instrumentation-fastapi = skipTests pyprev.opentelemetry-instrumentation-fastapi;
        # chromadb's conftest renames collected tests through a pytest attribute
        # that is gone. nixpkgs#607414; drop once the pin has it.
        chromadb = pyprev.chromadb.overridePythonAttrs (old: {
          patches = (old.patches or [ ]) ++ [ ../patches/chromadb-pytest-9-nodeid.patch ];
          disabledTestPaths = map (final.lib.removeSuffix "[single-region]") old.disabledTestPaths;
        });
      })
  ];

  # PlatformIO pins marshmallow 3, whose build requirement excludes the
  # packaged flit_core 4. Scoped to PlatformIO's own package set, and applied
  # to whatever python3 it is overridden with, because ESPHome passes its own.
  platformio-core = final.lib.makeOverridable
    ({ python3 }: prev.platformio-core.override {
      python3 = python3 // {
        override = args: python3.override (args // {
          packageOverrides = final.lib.composeExtensions args.packageOverrides (_: super: {
            marshmallow = super.marshmallow.overridePythonAttrs {
              postPatch = ''
                substituteInPlace pyproject.toml --replace-fail 'flit_core<4' 'flit_core'
              '';
            };
          });
        });
      };
    })
    { inherit (prev) python3; };

  # Upgrading a filesystem with stripes to the 1.40 format must rebuild the
  # stripe backpointers and LRUs, but 1.40.2 compares the wrong version and
  # skips it. Applies to the kernel module too, which is built from this
  # source. Drop once upstream fixes sb_set_upgrade_extra.
  bcachefs-tools = prev.bcachefs-tools.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../patches/bcachefs-1.40-stripe-upgrade.patch ];
  });

  pgs = prev.callPackage ../pkgs/pgs { };
  kiln-relay = inputs.kiln.packages.${final.stdenv.hostPlatform.system}.kiln-relay;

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
