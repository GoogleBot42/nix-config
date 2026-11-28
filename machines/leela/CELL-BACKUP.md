# Cellular backup: UniFi 5G Backup on leela

A UniFi 5G Backup (U5G, PoE-powered 5G RedCap modem with one GbE port) is the
backup Internet uplink. It is not a router: it is adopted by the UniFi Network
controller on s0 and hands its cellular WAN to the gateway through a GRE
tunnel. UniFi gateways bring that tunnel up themselves; leela does the same
by hand. Nothing here is supported by Ubiquiti, so the hardware checks below
matter.

Design in one picture:

```
 U5G ── PoE injector ── leela lan3 (RJ-45 right, untagged) ──┐
 (or any PoE switch port on VLAN 14 ── trunk, tagged 14 ──┘) br-cell 192.168.14.1
 U5G 192.168.14.2  ═══ GRE outer 192.168.14.2 ↔ .14.1 ═══ leela br-cell
      gre1 100.127.125.128/31  ─────── inner ───────  gre-cell 100.127.125.129/31
      wwan0 carrier IP (NAT)                           failover: default via 100.127.125.128 metric 512
```

- `br-cell` (`192.168.14.0/24`): the modem's home, a bridge of `lan3` (the
  right RJ-45, untagged, the modem's normal port through its PoE injector,
  pinned to 100 Mb/s full because the modem's PHY drops a 1000BASE-T link for
  a few seconds every several hours while the radio never exceeds a few tens
  of Mb/s) and
  `vlan-cell` (VLAN 14 on the trunk, so a PoE switch port on the cell VLAN
  works as well). The modem sits on leela directly because its 1 Gb/s PHY
  drops and renegotiates every few minutes on the Omada's 2.5G ports. DHCP
  hands out exactly one address, `192.168.14.2`, so the GRE outer endpoint
  never moves whatever port the modem is on. Option 43 and the DNS name `unifi`
  point it at the controller (`192.168.1.2`).
- `gre-cell`: the tunnel. Inner addresses are the firmware's fixed pair.
  MTU 1400, TCP MSS clamped by the existing `rt mtu` rule.
- Table 100 holds a standing default route through the tunnel, reached only
  by packets bound to `gre-cell` (policy rule 5300), so the backup can be
  probed while idle without routing anything else through it.
- `wan-failover.service` (`wan-failover.nix`) pings 1.1.1.1/8.8.8.8/9.9.9.9
  out of `wan` every 2 s. Three silent rounds, with the backup answering at
  that moment, add `default via 100.127.125.128 dev gre-cell metric 512` to
  the main table (the WAN lease's default is metric 1024) and flush the
  masqueraded conntrack entries; fifteen good rounds remove it again. A route
  in main rather than a policy rule because Tailscale's own fwmark rules pin
  its packets to the main table: this way the tailnet survives the failover
  too. If the backup does not answer either, the watchdog stays on the
  primary. The backup is probed once a minute while idle (it is metered).
  Transitions go to the journal, ntfy (`service-failures`) and node_exporter
  (`wan_failover_active`, `wan_probe_ok{interface}`).
  The idle backup probe (once a minute) also raises an alarm when the backup
  stops answering two probes in a row and clears it on the first answer
  (`wan_backup_silent`), so a dead cellular side is known within two minutes.
- `cell-modem-events.service` (`cell-modem-events.nix`) follows the dnsmasq
  journal and announces every DHCP discover on the cell network at once: a
  discover with no address is a modem reboot, one asking for its old address
  is an Ethernet link bounce. These are the events the five-minute check
  misses when the tunnel is back within a couple of minutes. State:
  `/var/lib/cell-modem-events/last-rejoin`; test with
  `echo "DHCPDISCOVER(br-cell) 192.168.14.2 00:11:22:33:44:55" | NTFY_DRY_RUN=1 cell-modem-events -`.
- `cell-backup-check.timer` (`cell-backup-check.nix`) checks the backup every
  five minutes, layer by layer, about 17 KB per run: carrier on `br-cell`,
  an ARP probe of the modem at `192.168.14.2`, three pings to 1.1.1.1 and an
  HTTPS fetch of `https://www.google.com/generate_204` bound to `gre-cell`, the
  carrier address from `ifconfig.co`, and the modem's last `DHCPDISCOVER` in
  the dnsmasq journal (no address in it = the modem rebooted, its old address
  = an Ethernet link bounce). Results go to node_exporter as
  `cell_backup_check_ok`, `_link_ok`, `_modem_ok`, `_ping_ok`, `_http_ok`,
  `_tunnel_rx_packets`, `_ping_rtt_seconds`, `_http_duration_seconds`,
  `_modem_rejoin_timestamp_seconds`, `_timestamp_seconds` and
  `_public_ip_info{ip}`; the unit exits 0 either way, so a dead backup shows
  on the dashboard rather than as a service-failure alert. A change between
  usable and unusable goes to ntfy once, naming the first layer that failed
  (router link, modem off the LAN, tunnel silent, carrier dropping ICMP or
  HTTPS) and when the modem last re-joined. The "Cellular backup" dashboard
  (`https://grafana.kif.neet.dev/d/cell-backup`) shows the layers next to
  the watchdog's state.
- Firewall: the modem may talk to the router for DHCP/DNS/ping/GRE, out the
  cable WAN for its own needs (eSIM, UniFi Mobility, firmware), and to s0 on
  the inform/STUN/speed-test ports. The main LAN may reach the modem. Nothing
  else crosses.

## Owner steps

### 1. Controller: the VLAN

Done in the UniFi Network application on s0 (`https://unifi.s0.neet.dev`,
10.6.109; the U5G needs 10.4.57 or later). The controller has no UniFi
gateway, so the network is a plain VLAN ("third-party gateway") with no
DHCP or gateway settings of its own:

- Settings → Networks: `cell`, VLAN ID 14, DHCP guarding on with
  `192.168.14.1` (leela) as the only trusted DHCP server.
- USW Lite 8 PoE port 8 is the uplink to leela's middle RJ-45 (`trunk`):
  native VLAN none, tagged "Allow All", so every network including `cell`
  reaches leela tagged.
- USW Lite 8 PoE port 1 is the fallback port for the modem: native VLAN
  `cell`, tagged VLANs blocked, PoE on. Any other switch port the modem may
  move to needs the same profile; the Omada's 2.5G ports do not hold its link.
- Device SSH is on (Settings → System → Device SSH Settings) with fry's
  public key registered, so the hardware check below works from fry.

### 2. Deploy leela

```sh
nix build .#nixosConfigurations.leela.config.system.build.toplevel --no-link
deploy --remote-build --debug-logs --skip-checks .#leela
```

Nothing changes for existing clients: the new VLAN, tunnel and watchdog sit
beside the live policy. After the deploy, from fry:

```sh
ssh leela ip -br addr show br-cell gre-cell   # 192.168.14.1/24, 100.127.125.129/31
ssh leela ip -4 rule                            # 5300: oif gre-cell lookup 100
ssh leela ip -4 route show table 100            # default via 100.127.125.128 dev gre-cell onlink
ssh leela ip -4 route show default              # only the wan route (metric 1024) while healthy
ssh leela systemctl status wan-failover         # active, "primary wan" in the log
```

### 3. The modem

Adopted 2026-11-22: MAC `74:f9:2c:b2:6e:e1`, firmware 1.4.3 (OpenWrt
22.03.5 underneath), lease `192.168.14.2`, parent USW Lite 8 PoE port 1.
Verified over SSH (`ssh jeremy@192.168.14.2`, fry's key):

- `gre1` is `link/gre 192.168.14.2 peer 192.168.14.1` with
  `100.127.125.128/31`: the modem peers with its default gateway, which is
  what `cellTunnel` in `networking.nix` assumes. The leela side answered
  (`wan_probe_ok{interface="gre-cell"}` went to 1 while a plan was active).
- The modem's own default route is leela (`default via 192.168.14.1`); the
  carrier interface is `rmnet_data0`, and the modem SNATs leela's tunnel
  address onto it (`-s 100.127.125.129 -o rmnet_data0 -j SNAT`), so the
  backup path is leela NAT + modem NAT + carrier CGNAT.
- A modem reboot forgets nothing that matters: the tunnel and its NAT are
  provisioned by the controller, not configured by hand.

**No plan yet.** The unit came open-box with the previous owner's Google Fi
eSIM still active; that profile was removed in the controller (device
settings → Cellular → eSIM → Remove eSIM) and the modem now reports no SIM
and eSIM disabled. Until a plan is added the tunnel is up but dead, the
watchdog never fails over (it only switches onto a backup that answers)
and the check reads 0. To add one:

- eSIM: Settings → Cellular → eSIM → Activate eSIM with the carrier's
  `LPA:1$...` activation code (UniFi Mobility at mobility.ui.com, or any
  data-only eSIM), or
- a physical data-only nano-SIM in the slot next to the reset button.
  T-Mobile Home Internet SIMs are refused and Verizon is unsupported (the
  device says so on its overview).

The Data Limit set while the foreign eSIM was active (1 MB, monthly) was
tied to that profile; check Settings → Cellular after adding a plan and
clear or resize it, or the new plan stops after 1 MB.

Plan: Tello unlimited data-only eSIM (T-Mobile), activated 2026-11-22 through the
controller (device → Settings → Cellular → eSIM → Activate eSIM with the
code from Tello's "My SIM" page, Manual Install tab).

Checks with a plan active, from leela (root); the modem does not answer
pings on its inner address, so go straight to the Internet:

```sh
ping -c3 -I gre-cell 8.8.8.8              # Internet via cellular (~40 ms on T-Mobile here)
ping -c3 -M do -s 1372 -I gre-cell 8.8.8.8   # largest unfragmented payload at MTU 1400
systemctl start cell-backup-check         # fills cell_backup_check_* right away
```

One run of the check moved 11 KB in and 6 KB out (systemd's IP
accounting on the unit), so at every five minutes the check costs about 1.8 GB a year as the
Known limits say. The carrier address is CGNAT (172.58.x.x).

### 4. Failover drill

Pulling the modem's cable from leela's right RJ-45 (`wan`) is the real
test. A scripted equivalent runs as root on leela and brings every link
back up on exit whatever happens (`ip link set wan down` behaves like the
cable-out, `ip link set br-cell down` like the modem vanishing):

```sh
ip link set wan down;        sleep 20   # failover within ~6 s; curl -4 ifconfig.co shows 172.58.x.x
ip link set br-cell down;  sleep 25   # backup dies while failed over: stays, both probes 0, no flapping
ip link set wan up;          sleep 25   # back on the cable at the first answer (~12 s with the DHCP renewal)
ip link set br-cell up                  # backup healthy again within a minute
```

Run 2026-11-22 with exactly those results; `journalctl -fu wan-failover`
narrates each step and ntfy gets the failover and restore messages. The
LAN rides cellular (30-85 Mbps down, 1-3 Mbps up) for about a minute and
active connections are reset twice, so pick the moment.

What the watchdog does in each failure:

- Cable out or upstream dead with link up: primary probes fail, the backup
  is probed on demand and, if it answers, carries traffic after three
  silent rounds. This needs the reverse-path filter off on `gre-cell`
  (`IPv4ReversePathFilter=no`): with the cable out, main has no route to
  the Internet and the kernel's loose filter would otherwise drop the
  probe replies arriving on the tunnel.
- Backup dead while on the cable: nothing changes; the metric and the
  check's ntfy say so.
- Both dead: stays on whichever it is on and logs every minute.
- Backup dies while failed over: the first answer from the cable brings it
  back instead of waiting out the fifteen-round flap guard.

## Known limits

- IPv4 only. The modem's IPv6 is lost at every reboot even on UniFi gateways;
  the main LAN has no IPv6 anyway (`mainLanIpv6`).
- Double NAT on the backup path (leela to the tunnel address, the modem to
  the carrier, and the carrier is CGNAT). Inbound anything is impossible
  while failed over; Tailscale keeps working through DERP.
- 5G RedCap: reviews measure 30-85 Mbps down and 1-3 Mbps up. The UniFi
  Mobility plan is 10 GB a year; the watchdog's idle probes use about 50 MB
  of that and the five-minute check (two TLS fetches, ~17 KB) about 1.8 GB.
- The failover decision is leela's alone; the controller's own WAN failover
  features need a UniFi gateway and are not involved.
