# s0's power outage handling against NUT's dummy driver, which reports
# whatever UPS state the test writes into a file. A blip must do nothing, a
# short outage must alert and cancel, a long one must alert and power off, and
# a low battery must power off without waiting. The USB driver itself is
# outside what this test proves.
{ pkgs }:
let
  graceSec = 25;
  # On disk, so it survives the power-off.
  notifyLog = "/var/lib/ntfy-log";
  state = "/var/lib/fake-ups.dev";

  machine = { lib, pkgs, ... }: {
    imports = [ ../machines/storage/s0/ups.nix ];

    options.ntfy-alerts.notify = lib.mkOption { type = lib.types.path; };

    config = {
      ntfy-alerts.notify = pkgs.writeShellScript "record-notification" ''
        echo "$2 | $4 | $5" >> ${notifyLog}
        sync
      '';
      outageShutdown = { inherit graceSec; };
      power.ups.ups.apc = {
        driver = lib.mkForce "dummy-ups";
        port = lib.mkForce state;
        directives = lib.mkForce [
          "driver = dummy-ups"
          "port = ${state}"
          "mode = dummy-once"
          "ignorelb"
          "override.battery.runtime.low = 240"
          "override.battery.charge.low = 30"
        ];
      };
      systemd.tmpfiles.rules = [
        "f+ ${state} 0644 root root - ups.status: OL\\nbattery.charge: 100\\nbattery.runtime: 760\\n"
      ];
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "ups-outage";

  nodes = {
    brief = machine;
    long = machine;
    low = machine;
  };

  testScript = ''
    import time

    def ups(node, status, charge=100, runtime=760):
        node.succeed(
            f"printf 'ups.status: {status}\\nbattery.charge: {charge}\\nbattery.runtime: {runtime}\\n' > ${state}.new"
            " && mv ${state}.new ${state}"
        )

    def alerts(node):
        return node.succeed("cat ${notifyLog} 2>/dev/null || true")

    start_all()
    for node in (brief, long, low):
        node.wait_for_unit("multi-user.target")
        node.wait_until_succeeds("upsc apc@localhost ups.status | grep -x OL", timeout=60)
        node.wait_until_succeeds("journalctl -u upsmon -u upsd | grep -i 'logged into UPS'", timeout=60)
        assert alerts(node) == "", alerts(node)

    with subtest("the login is not readable by other users"):
        for path in ("/run/ups-password/password", "/run/nut/upsd.users", "/run/nut/upsmon.conf"):
            long.succeed(f"test -s {path}")
            long.fail(f"su -s /bin/sh nobody -c 'cat {path}'")

    # Each case has its own machine, so the waits overlap.
    ups(long, "OB", charge=90)
    started = time.monotonic()
    ups(low, "OB", charge=60, runtime=200)

    with subtest("a low battery powers off before the grace time"):
        low.wait_for_shutdown()
        took = time.monotonic() - started
        assert took < ${toString graceSec}, f"took {took:.0f} s"

    with subtest("a blip is not reported"):
        ups(brief, "OB")
        brief.wait_until_succeeds("journalctl -u upsmon | grep -i 'on battery'", timeout=20)
        ups(brief, "OL")
        time.sleep(15)
        assert alerts(brief) == "", alerts(brief)

    with subtest("a long outage alerts, then powers off"):
        long.wait_for_shutdown()

    with subtest("mains returning cancels the power-off"):
        ups(brief, "OB", charge=95)
        brief.wait_until_succeeds("grep 'Power outage' ${notifyLog}", timeout=25)
        ups(brief, "OL", charge=94)
        brief.wait_until_succeeds("grep 'Power restored' ${notifyLog}", timeout=20)
        time.sleep(${toString graceSec})
        assert "shutting down" not in alerts(brief), alerts(brief)

    long.start()
    low.start()
    for node in (long, low):
        node.wait_for_unit("multi-user.target")
        log = alerts(node)
        print(log)
        assert "is shutting down: power outage" in log, log
        # The fresh boot is on mains and must stay up without a new alert.
        assert log.count("shutting down") == 1, log
    assert "Power outage" in alerts(long), alerts(long)
  '';
}
