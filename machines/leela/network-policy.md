# Leela network policy

`machines/leela/networking.nix` configures the Mono Gateway Development Kit as
the edge router for three local networks plus one WAN uplink and a cellular
backup uplink. The policy was cross-checked against the OpenWrt APU2 backup
from 2026-07-21; the cellular backup ([CELL-BACKUP.md](./CELL-BACKUP.md)),
the admin VLAN, the PIA VLAN and the isolated VLANs (guest, work) are the
additions to it.

## Interfaces and networks

| Role | Interface | Network | Address on router | DHCP pool | Notes |
| --- | --- | --- | --- | --- | --- |
| WAN | `wan` | ISP/uplink | DHCP/RA from provider | n/a | One SFP+ port. Interface names must be confirmed on the serial console before cutover. |
| Main LAN | `br-main` | `192.168.1.1/21` | `192.168.1.1` | `192.168.0.100`-`192.168.0.249` | Native/untagged on the three RJ-45 access ports and VLAN 5 on the SFP+ trunk. IPv4-only until `mainLanIpv6` is switched on. |
| IoT | `vlan-iot` | `192.168.8.1/22` | `192.168.8.1` | `192.168.8.100`-`192.168.8.249` | VLAN 2 on the SFP+ trunk. IPv4-only. |
| Management | `vlan-management` | `192.168.13.1/24` | `192.168.13.1` | `192.168.13.100`-`192.168.13.249` | VLAN 4 on the SFP+ trunk. IPv4-only. |
| Cell | `vlan-cell` | `192.168.14.1/24` | `192.168.14.1` | `192.168.14.2` only | VLAN 14 on the trunk. Home of the UniFi 5G Backup modem; one DHCP address so the GRE endpoint is fixed. IPv4-only. |
| Admin | `vlan-admin` | `192.168.15.1/24` | `192.168.15.1` | `192.168.15.100`-`192.168.15.249` | VLAN 15 on the trunk; the Infosphere SSID. May open connections to every other VLAN by address. IPv4-only. |
| PIA | `vlan-pia` | `192.168.16.1/24` | none (`192.168.16.1` is the VPN container) | `192.168.16.100`-`192.168.16.249` | VLAN 16 on the trunk; the Panama Wormhole SSID. Not an interface of the router: it lives inside the PIA VPN container, which is its only gateway. Everything goes through the PIA tunnel; nothing reaches the LANs. IPv4-only. |
| Guest | `vlan-guest` | `192.168.17.1/24` | `192.168.17.1` | `192.168.17.100`-`192.168.17.249` (2 h leases) | VLAN 17 on the trunk; the Planet Express Lobby SSID. Isolated: public Internet only, DHCP, DNS and ping from the router, no other VLAN. IPv4-only. |
| Work | `vlan-work` | `192.168.18.1/24` | `192.168.18.1` | `192.168.18.100`-`192.168.18.249` | VLAN 18 on the trunk; the Central Bureaucracy SSID. Isolated exactly like guest; work devices may see each other (no client isolation on the SSID). IPv4-only. |
| VPN bridge | `br-vpn` | `10.100.0.1/24` | `10.100.0.1` | n/a | Host side of the PIA VPN container (`10.100.0.2`). Never forwarded. |
| Cell tunnel | `gre-cell` | `100.127.125.128/31` | `100.127.125.129` | n/a | GRE to the modem (`192.168.14.1` ↔ `192.168.14.2`), MTU 1400. Carries the default route only while failed over. |

`trunk` is the tagged LAN trunk; `lan1` and `lan2` are the untagged main-LAN
access ports; `lan3` is the untagged cell access port for the 5G modem, bridged
with the trunk's VLAN 14 as `br-cell`. Each name is pinned to a physical port by MAC in
`networking.nix`; the kernel `eth*` names are only a bench-time fallback.

## Router-local access

The nftables `input` chain is default-deny.

Allowed to the router:

- Loopback and established/related return traffic.
- `tailscale0` — backup admin path; access control is handled by Tailscale ACLs.
  (The stock NixOS firewall and its `trustedInterfaces` handling are disabled
  on this machine, so this is granted explicitly.)
- On the bench only (`bench = true` in `networking.nix`): SSH from the live
  LAN `192.168.0.0/21` arriving on WAN, because that is the only path to the
  router while it sits behind the old gateway. An assertion keeps this rule
  out of the live build.
- From the local LAN interfaces (`br-main`, `vlan-iot`, `vlan-management`
  and `vlan-admin`): DHCP and ICMP. From `br-main` and `vlan-admin` also DNS
  and Tailscale's UDP port, so tailnet peers on the LAN reach the router
  without a relay. This is an allowlist: a new listener on the router is not
  reachable from a LAN until it is added to the `input` chain.
- From `vlan-cell`: DHCP, DNS, ICMP, and GRE from the modem's fixed address.
  The modem is a vendor appliance and gets nothing else (no SSH, no metrics).
- From the isolated VLANs (`vlan-guest`, `vlan-work`): DHCP, DNS and ICMP
  echo only. Their clients are strangers or someone else's property; the
  router offers them no SSH, no metrics and no proxy. They are not in
  `lan_ifaces`, so the LAN rules never apply to them.
- From `gre-cell`: ICMP echo and the error types PMTU needs. The router is a
  NAT client inside the tunnel, so nothing initiates towards it.
- From `br-vpn`: TCP 8888 (tinyproxy) from the VPN container's address only,
  which is how the container reaches PIA's API before its tunnel exists.
- WAN DHCPv4 replies to the router's DHCP client.
- WAN DHCPv6 client traffic.
- WAN ping: ICMPv4 echo-request and ICMPv6 echo-request/echo-reply (rate
  limited for ICMPv6), matching OpenWrt's `Allow-Ping`/`Allow-ICMPv6-Input`.
- WAN IGMP, matching OpenWrt's `Allow-IGMP`.
- WAN ICMP/ICMPv6 control/error traffic required for path MTU discovery,
  neighbor/router discovery, and IPv6 control-plane operation.

Blocked to the router:

- Invalid connection-tracking state.
- New WAN connections to router services. There is no WAN SSH, DNS, web, or
  other service exposure.
- Everything from the LAN VLANs that is not on the allowlist above, rejected
  so clients fail fast. In particular:
  - SSH and node_exporter, which are reachable over the tailnet only. Without
    the tailnet the way into the router is the serial console.
  - DNS queries from IoT and management VLANs. These devices are untrusted;
    they are also not offered a resolver via DHCP, and the reject ensures
    they cannot use the router for DNS-based exfiltration even if they try
    anyway.
  - The PIA bootstrap proxy (`tcp/8888` on the bridge address). The bridge
    address is a router-local address like any other, and the proxy exists
    for the VPN container alone; tinyproxy's own allow list is the second
    line.

## Forwarding

The nftables `forward` chain is default-deny. TCP MSS is clamped to path MTU
in both directions on both WAN interfaces (OpenWrt `mtu_fix`; on the tunnel
this is what keeps TCP working at MTU 1400).

Allowed forwarding:

- Established/related return traffic.
- New traffic from `br-main`, `vlan-admin` or an isolated VLAN (`vlan-guest`,
  `vlan-work`) to either WAN interface (`wan` or `gre-cell`). Which one carries it is a routing decision
  made by the failover watchdog, not a firewall one. For every source but
  `vlan-admin` this means the public Internet only: see the non-public drop
  under blocked forwarding.
- New traffic from `vlan-admin` to any other VLAN (`br-main`, `vlan-iot`,
  `vlan-management`, `vlan-cell`). Only replies come back; nothing on those
  VLANs can initiate towards the admin VLAN, and broadcast or discovery
  traffic (mDNS, SSDP, Wake-on-LAN) does not cross.
- The modem (`192.168.14.2`) to the cable WAN, for its own eSIM, UniFi
  Mobility and firmware traffic.
- The modem to the UniFi controller on s0: TCP 8080 (inform) and 6789
  (speed test), UDP 3478 (STUN), to `192.168.1.2` on the main LAN and to the
  management VLAN (s0 holds a dynamic lease there).
- `br-main` to `vlan-cell`, so the trusted LAN can reach the modem.
- zoidberg (`192.168.0.121`) to the LG TV (`192.168.8.192`) on TCP
  3001, the TV's control API, so the box plugged into the TV can set and
  follow its volume. Both addresses are pinned leases. This is the only
  main-to-IoT path; the TV cannot initiate anything.
- WAN ICMPv6 echo and control/error forwarding needed for PMTU/NDP behavior
  (rate limited), matching OpenWrt's `Allow-ICMPv6-Forward`.

Blocked forwarding:

- Anything entering or leaving `br-vpn`, stated before every accept rule.
  The PIA VLAN never appears in this chain at all: its interface is inside
  the VPN container (see below).
- Private, CGNAT and link-local destinations through either WAN interface
  (`10/8`, `172.16/12`, `192.168/16`, `100.64/10`, `169.254/16`) from every
  source except `vlan-admin`, dropped before any WAN accept. The WANs lead to
  private addresses of their own (the cable gateway's management page at
  `10.0.0.1`, the cell modem's NAT side inside the tunnel, whatever the
  ISP exposes upstream), and "Internet access" does not include them. The
  admin VLAN is the one network allowed there, consistent with its role.
  The cable gateway's own addresses, `10.0.0.1` (its web page) and
  `192.168.100.1` (the cable-modem side, ping only), are outside the WAN
  subnet, so `wan` carries an on-link host route for each; without those
  routes the ISP's gateway swallows the packets. Both answer the router's
  public WAN address, so admin traffic to them is masqueraded like any other.
- New IoT-to-WAN and management-to-WAN traffic.
- IoT-to-main, IoT-to-management, management-to-main, and management-to-IoT
  traffic unless a future explicit rule is added.
- Main-to-IoT traffic other than the one TV control rule above. IoT holds
  cameras, so the isolation is meant in both directions.
- Traffic between an isolated VLAN (`vlan-guest`, `vlan-work`) and any other
  VLAN, in either direction; the admin VLAN does not reach them either,
  there is nothing there to administer. Whether clients on the same isolated
  VLAN see each other is not a router matter: it is the access points'
  client isolation setting in the UniFi controller, on for the guest SSID
  and off for the work SSID.
- All other new WAN-to-LAN traffic.

The OpenWrt config also carried `Allow-IPSec-ESP` and `Allow-ISAKMP` WAN→LAN
forward rules. They were dropped here: without any DNAT/port-forward those
rules could never match (inbound WAN traffic is addressed to the router
itself), and outbound-initiated IPsec from the LAN already works through
conntrack. Add an explicit DNAT if inbound IPsec to a specific host is ever
needed.

### Fast path

Forwarding is CPU-bound on this SoC (about 1 Gbit/s per core, a single flow
never spreads beyond one core), so established TCP and UDP connections take
an nftables flowtable (`inet fastpath`, loaded by `nftables-fastpath.service`
once the interfaces exist). The policy above is still what decides: a flow
is only added to the flowtable by a chain that runs after the `forward`
chain, on a packet in `established` state, so nothing the policy denies is
ever fast-pathed, and conntrack keeps tracking the connection (FIN/RST
always take the full path). The flowtable covers `br-main`, the IoT,
management, admin, guest, work and cell VLANs and `wan`, so it serves LAN-to-WAN
NAT traffic and admin-to-other-VLAN traffic alike. `gre-cell` is deliberately
not in it, so traffic on the cell backup keeps the full path and its MTU
handling. Rules that need to see every packet of a connection (per-packet
counters, logging) would not see fast-pathed packets; there are none today.

## PIA VLAN

Clients on VLAN 16 reach the Internet only through the PIA WireGuard tunnel,
and reach nothing else. The leak protection is the topology of the
`pia-vpn` module (`common/network/pia-vpn`), not a firewall rule here:

- The VLAN interface `vlan-pia` is created on the trunk by the VPN
  container's unit and moved into the container by nspawn. The router has no
  address on it and no route to it, so no host rule can send its traffic out
  `wan` or `gre-cell`.
- Inside the container, `192.168.16.1` is the DHCP server (networkd,
  `.100`-`.249`, MTU 1420 announced), the resolver (unbound, forwarding over
  DNS-over-TLS to Quad9 and Cloudflare through the tunnel, private addresses
  stripped from answers) and the only gateway.
  The container's default route is the tunnel; its bridge side has no gateway
  at all. Forwarding from `vlan-pia` is accepted to the tunnel and dropped
  otherwise, so the VLAN cannot reach the bridge (the host's proxy, any
  service container) either.
- The container itself answers the VLAN for DHCP, DNS and ping only. It runs
  no sshd (it is administered with `nixos-container root-login`),
  so a VLAN client finds no service to attack on its gateway.
- The tunnel's encrypted UDP leaves from the router's own namespace (the
  WireGuard interface is created on the host and moved into the container)
  and follows the router's default route, so it fails over to the cellular
  backup with everything else.
- With the tunnel down the VLAN has no connectivity at all, by design.
- IPv4-only: the container's VLAN side has no link-local address and
  announces no router, so no client can route IPv6 around the tunnel.

Consequences: `.lan` names do not resolve on this VLAN, the LANs are not
reachable from it, and its leases are not in the DHCP leases dashboard
(they are networkd's, inside the ephemeral container, and start over with
it). The exit country is the module's default (`swiss`).

## IPv6

The WAN interface runs a DHCPv6 client (solicited even without RA M/O flags,
like OpenWrt's `wan6`) and requests a delegated prefix, so the router itself
has global IPv6 connectivity. Announcing the delegated prefix on `br-main`
(SLAAC, dnsmasq as RDNSS, routed rather than NATed, same default-deny forward
policy) is implemented behind `mainLanIpv6` in `networking.nix` and kept off
for the gateway swap; the OpenWrt router never announced a prefix either. IoT
and management have IPv6 disabled entirely (no link-local, no RA): they have
no WAN egress, so global addresses would only widen their local attack
surface. The PIA VLAN has none either (the tunnel carries only IPv4).

## NAT

The IPv4 NAT table masquerades only packets leaving through `wan` or
`gre-cell` whose source is in `internetCidrs`: the main LAN, the admin VLAN,
the isolated VLANs and the cell VLAN (for the modem's own egress). Inside the tunnel the modem NATs again to the
carrier address, so the backup path is double NAT behind CGNAT.

## Failover

`wan-failover.nix` runs a watchdog that pings public resolvers out of `wan`
every 2 s. After three silent rounds, if the tunnel answers a probe at that
moment, it adds a default route through `gre-cell` to the main table at
metric 512 (the WAN lease's is 1024) and flushes the masqueraded conntrack
entries; after fifteen answered rounds it removes the route again. The
switch is a main-table route rather than a policy rule because Tailscale's
fwmark rules pin its own packets to the main table. Table 100 holds a
standing default through the tunnel reached only by packets bound to
`gre-cell` (rule 5300, below Tailscale's 5210-5270), which is how the backup
is probed while idle. State is exported as `wan_failover_active` and
`wan_probe_ok{interface}` through node_exporter and announced on ntfy.

## DNS

dnsmasq serves the LAN interfaces only (`local-service`, `except-interface`
WAN, DNS rebind protection on). Its single upstream (`no-resolv`) is unbound on
`127.0.0.1:5335` (`dnsOverTls`, `common/network/dns-over-tls.nix`), which
forwards over DNS-over-TLS to Quad9 (`9.9.9.9`, `149.112.112.112`) and
Cloudflare (`1.1.1.1`, `1.0.0.1`), authenticated by certificate name, so the
ISP sees TCP 853 to those four addresses and no query content.
systemd-resolved is disabled on this machine and DHCP-learned ISP resolvers
are deliberately not used. Main-LAN clients receive
the router as their resolver over DHCPv4 and RDNSS; IoT and management receive
no resolver at all. The isolated VLANs receive the router as resolver too;
dnsmasq answers `.lan` names for every attached subnet, so a guest or work
client can learn a LAN host's address by name, but cannot reach it. The cell VLAN receives the router as resolver plus DHCP
option 43 and the name `unifi`, both pointing at the UniFi controller on s0,
because the modem cannot discover a controller on another VLAN by itself.
