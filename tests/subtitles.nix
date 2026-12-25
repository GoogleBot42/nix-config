# Runs s0's subtitle jobs (machines/storage/s0/subtitles) for real, in a
# container like the one they live in on s0: a library of synthetic speech, a
# stand-in for Bazarr's API and the smallest Whisper model. It checks that the jobs do their work inside their sandboxes
# and that the sandboxes hold what the module says they hold.
{ pkgs }:
let
  library = "/data/samba/Public/Media/TV/Show";
  synced = "${library}/Show - S01E01";
  wanted = "${library}/Show - S01E02";

  tinyModel = pkgs.fetchurl {
    url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-tiny.en.bin";
    hash = "sha256-kh5M+Ghv3Zk9zQgaXaW2w2W/3hFi5ysI11rHUomSCx8=";
  };

  # Forty spoken sentences with uneven pauses, as an audio-only "video", and
  # a subtitle for it whose every line is five seconds late.
  makeLibrary = pkgs.writers.writePython3Bin "make-library" { flakeIgnore = [ "E501" ]; } ''
    import subprocess
    import sys
    import wave

    stem = sys.argv[1]
    words = "the quick brown fox jumps over a lazy dog while seven wizards quietly judge every boxing match near my frozen garden".split()
    frames, cues, rate = b"", [], 22050
    for n in range(40):
        text = " ".join(words[(n * 3 + k) % len(words)] for k in range(6))
        subprocess.run(["espeak-ng", "-w", "/tmp/line.wav", text], check=True)
        with wave.open("/tmp/line.wav") as line:
            assert line.getframerate() == rate and line.getnchannels() == 1
            speech = line.readframes(line.getnframes())
        frames += b"\0\0" * int(rate * (0.7 + (n * 7 % 5) * 0.6))
        start = len(frames) / 2 / rate
        frames += speech
        cues.append((start, len(frames) / 2 / rate, text))
    with wave.open("/tmp/all.wav", "w") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(rate)
        out.writeframes(frames)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", "/tmp/all.wav", "-c:a", "flac",
                    "-metadata:s:a:0", "language=eng", stem + ".mkv"], check=True)


    def stamp(seconds):
        ms = round(seconds * 1000)
        return f"{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02},{ms % 1000:03}"


    with open(stem + ".en.srt", "w") as srt:
        for n, (start, end, text) in enumerate(cues, 1):
            srt.write(f"{n}\n{stamp(start + 5)} --> {stamp(end + 5)}\n{text}\n\n")
  '';

  fakeBazarr = pkgs.writers.writePython3Bin "fake-bazarr" { flakeIgnore = [ "E501" ]; } ''
    import json
    from http.server import BaseHTTPRequestHandler, HTTPServer

    ANSWERS = {
        "/api/episodes/wanted": [{"sonarrEpisodeId": 2, "missing_subtitles": [{"code2": "en", "forced": False}]}],
        "/api/episodes": [{"sonarrEpisodeId": 2, "path": "${wanted}.mkv"}],
        "/api/movies/wanted": [],
    }


    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            known = self.headers.get("X-API-KEY") == "test-key"
            self.send_response(200 if known else 401)
            self.end_headers()
            if known:
                self.wfile.write(json.dumps({"data": ANSWERS[self.path.split("?")[0]]}).encode())


    HTTPServer(("127.0.0.1", 6767), Handler).serve_forever()
  '';

  # Only the two libraries of the media directory, writable; no other
  # service's state; no network interface but loopback; nothing else writable.
  libraryProbe = pkgs.writeShellScript "probe" ''
    set -eu
    PATH=${pkgs.coreutils}/bin
    [ "$(echo $(ls /data/samba/Public/Media))" = "Movies TV" ]
    touch /data/samba/Public/Media/TV/probe && rm /data/samba/Public/Media/TV/probe
    ! touch /data/samba/Public/Media/probe 2>/dev/null
    ! ls /var/lib/bazarr 2>/dev/null
    ! touch /etc/probe 2>/dev/null
    [ "$(ls /sys/class/net)" = "lo" ]
    echo sandbox-probe-ok
  '';

  # No library and no other service's state at all. subgen also has no
  # network interface but loopback; subtitle-wanted needs the container's.
  blindProbe = pkgs.writeShellScript "probe" ''
    set -eu
    PATH=${pkgs.coreutils}/bin
    ! ls /data/samba/Public/Media 2>/dev/null
    ! ls /var/lib/bazarr 2>/dev/null
    ! touch /etc/probe 2>/dev/null
    [ "$1" != isolated ] || [ "$(ls /sys/class/net)" = "lo" ]
    echo sandbox-probe-ok
  '';
in
pkgs.testers.runNixOSTest {
  name = "subtitles";

  nodes.machine = {
    virtualisation.memorySize = 3072;
    virtualisation.cores = 4;

    users.groups.public_data.gid = 994;
    users.users.subtitles = { isSystemUser = true; uid = 398; group = "public_data"; };
    users.users.bazarr = { isSystemUser = true; uid = 399; group = "public_data"; };

    environment.systemPackages = [ makeLibrary pkgs.espeak-ng pkgs.ffmpeg ];

    # What Bazarr leaves on s0: a private directory with its configuration.
    systemd.tmpfiles.rules = [
      "d /var/lib/bazarr 0700 bazarr public_data -"
      "d /var/lib/bazarr/config 0755 bazarr public_data -"
      "f /var/lib/bazarr/config/config.yaml 0644 bazarr public_data - auth:\\n\\x20\\x20apikey:\\x20test-key\\n"
      "d /var/lib/subtitle-sync 0750 subtitles public_data -"
      "d /var/lib/subtitle-generate 0750 subtitles public_data -"
      "d /data/samba/Public/Media 2775 bazarr public_data -"
    ];

    containers.servarr = {
      autoStart = true;
      ephemeral = true;
      privateNetwork = true;
      bindMounts = pkgs.lib.genAttrs
        [ "/var/lib/bazarr" "/var/lib/subtitle-sync" "/var/lib/subtitle-generate" "/data/samba/Public/Media" ]
        (path: { hostPath = path; isReadOnly = false; });

      config = { lib, ... }: {
        imports = [ ../machines/storage/s0/subtitles ];
        nixpkgs.pkgs = pkgs;

        users.groups.public_data.gid = 994;
        users.users.subtitles = { isSystemUser = true; uid = 398; group = "public_data"; };
        users.users.bazarr = { isSystemUser = true; uid = 399; group = "public_data"; };

        systemd.services.bazarr = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${fakeBazarr}/bin/fake-bazarr";
        };

        systemd.services.subgen.environment = {
          WHISPER_CPP_MODEL = lib.mkForce "${tinyModel}";
          WHISPER_MODEL = lib.mkForce "tiny.en";
        };

        # Run from inside each unit's own sandbox.
        systemd.services.subtitle-sync.serviceConfig.ExecStartPost = libraryProbe;
        systemd.services.subtitle-generate.serviceConfig.ExecStartPost = libraryProbe;
        systemd.services.subtitle-wanted.serviceConfig.ExecStartPost = "${blindProbe} shared";
        systemd.services.subgen.serviceConfig.ExecStartPost = "${blindProbe} isolated";

        # The test starts the jobs itself.
        systemd.timers.subtitle-sync.enable = false;
        systemd.timers.subtitle-generate.enable = false;
      };
    };
  };

  testScript = ''
    machine.wait_for_unit("container@servarr.service")
    machine.succeed(
        "install -d -m 2775 -o bazarr -g public_data /data/samba/Public/Media/TV '${library}'",
        "install -d -m 2775 -o bazarr -g public_data /data/samba/Public/Media/Movies /data/samba/Public/Media/Transmission",
        "make-library '${synced}'",
        "cp '${synced}.mkv' '${wanted}.mkv'",
        "touch -d '2 days ago' '${wanted}.mkv'",
        "chown -R bazarr:public_data /data/samba/Public/Media && chmod -R g+w /data/samba/Public/Media",
    )
    machine.wait_until_succeeds("systemctl -M servarr is-active bazarr.service")
    before = machine.succeed("head -n 2 '${synced}.en.srt'")

    with subtest("subtitle-sync moves a late subtitle back and keeps the original"):
        machine.succeed("systemctl -M servarr start subtitle-sync.service")
        print(machine.succeed("cat /var/lib/subtitle-sync/results.jsonl"))
        assert before != machine.succeed("head -n 2 '${synced}.en.srt'"), "the subtitle was not corrected"
        machine.succeed("grep -q '\"outcome\": \"corrected\"' /var/lib/subtitle-sync/results.jsonl")
        machine.succeed("test -f '/var/lib/subtitle-sync/originals${synced}.en.srt'")
        machine.fail("ls '${library}' | grep -q bak")
        assert machine.succeed("stat -c %G:%a '${synced}.en.srt'").strip() == "public_data:664"

    with subtest("subtitle-generate writes a subgen subtitle for the wanted video only"):
        machine.succeed("systemctl -M servarr start subtitle-generate.service")
        print(machine.succeed("journalctl -M servarr -u subtitle-wanted -u subgen -u subtitle-generate --no-pager -o cat"))
        print(machine.succeed("head -n 12 '${wanted}.subgen.en.srt'"))
        assert machine.succeed("stat -c %U:%G:%a '${wanted}.subgen.en.srt'").strip() == "subtitles:public_data:664"
        machine.succeed("grep -qi 'fox\\|wizards\\|garden' '${wanted}.subgen.en.srt'")
        machine.fail("test -e '${synced}.subgen.en.srt'")
        machine.wait_until_fails("systemctl -M servarr is-active subgen.service", timeout=120)

    with subtest("a second run does nothing, and a provider subtitle replaces the generated one"):
        machine.succeed("systemctl -M servarr start subtitle-generate.service")
        machine.succeed("test -e '${wanted}.subgen.en.srt'")
        machine.succeed("cp '${synced}.en.srt' '${wanted}.en.srt'")
        machine.succeed("systemctl -M servarr start subtitle-generate.service")
        machine.fail("test -e '${wanted}.subgen.en.srt'")

    with subtest("each unit ran inside the sandbox the module describes"):
        for unit in ["subtitle-sync", "subtitle-wanted", "subgen", "subtitle-generate"]:
            machine.succeed(f"journalctl -M servarr -u {unit}.service -o cat | grep -q sandbox-probe-ok")
  '';
}
