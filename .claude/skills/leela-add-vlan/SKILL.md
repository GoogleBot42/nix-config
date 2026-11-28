---
name: leela-add-vlan
description: Add a new VLAN / wifi network to the home network behind leela (the NixOS gateway), end to end - router config, policy docs, the Omada switch, the UniFi controller network and SSID, deploy and verification. Use when the owner asks for a new VLAN, a new SSID, or a new isolated/guest/work network.
---

# Add a VLAN behind leela

A VLAN lives in four places, and all four must agree on the id:
`machines/leela/networking.nix` (router), the Omada switch (trunk tagging),
the UniFi controller (network + SSID), and the docs. Do them in that order.
The owner picks the SSID name first (Futurama theme: MOMCorp Intranet,
EyePhone, Infosphere, Panama Wormhole, Planet Express Lobby, Central
Bureaucracy are taken); offer three or four options with AskUserQuestion.

## 1. Choose id and subnet

- VLAN id: next free one. Ids in use are listed in the policy table in
  `machines/leela/network-policy.md`; the `VLAN ids must be distinct`
  assertion in `networking.nix` catches collisions at build time.
- Subnet: `192.168.<id>.0/24`, router `.1`, DHCP pool `.100`-`.249`. The
  main LAN is `192.168.0.0/21` and IoT `192.168.8.0/22`, so ids 14 and up
  are the ones that fit this convention.
- Interface name: `vlan-<name>`. dnsmasq tag = `<name>`; the DHCP leases
  dashboard labels leases by that tag automatically, nothing to add there.

## 2. Router config (`machines/leela/networking.nix`)

Decide what kind of network it is:

- **Isolated (Internet only, nothing else)** - guest, work, anything
  untrusted. Add one entry to `isolatedVlans`; everything else (netdev,
  trunk membership, address, dnsmasq range and options, firewall input and
  forward rules, NAT, flowtable, the id assertion) is derived from it.
  Pick `leaseTime` for the audience (`2h` for transients, `12h` otherwise).
- **Anything else** (reaches some VLAN, is reached by some VLAN, needs
  services on the router) - follow the admin VLAN as the template. Every
  place it touches: the `<name>If` name, the attrset with addresses, the
  `20-` netdev, the trunk's `VLAN = [...]` list, the `40-` network
  (IPv4-only: `LinkLocalAddressing = "no"`), `lanIfs` (only if it may reach
  router services), `internetCidrs` (only if it gets WAN egress), dnsmasq
  `dhcp-range` + `dhcp-option` router/dns-server, explicit nft `forward`
  rules (one source, one destination, named ports where possible), the
  flowtable's `fastpathIfs`, the id assertion, and the header comment's
  trunk list.

Standing rule from the owner: WAN forwarding means the public Internet. The
`non_public4` drop before the WAN accept applies to every source except
`vlan-admin`; do not add exceptions for a new VLAN.

Then:

```bash
nix run nixpkgs#nixpkgs-fmt -- machines/leela/networking.nix
nix build .#nixosConfigurations.leela.config.system.build.toplevel --no-link
```

## 3. Docs

- `machines/leela/network-policy.md`: a row in the interfaces table, and
  the router-local access / forwarding / NAT / fast path / DNS sections
  wherever the new VLAN's treatment differs from what is written.
- `machines/leela/README.md`: the trunk row of the port table lists the
  tagged VLAN ids.
- `machines/leela/networking.nix` header comment: the trunk's VLAN list.

Commit, push, open the PR (`git-forges` skill, or hand over the
`pulls/new/<branch>` link that the push prints). The deploy happens from
master after the merge, so the switch and controller can be done while the
PR waits.

## 4. Omada switch (ES210X-M2, http://192.168.0.239)

Login page: the owner types the password; Claude cannot. Then, with the
Chrome tools:

1. Sidebar VLAN > 802.1Q VLAN, then `+ Add` above the table.
2. VLAN ID, VLAN Name, then the **Tagged port** radio for ports 1, 7, 9 and
   10 (the trunks: old uplink, s0, leela DAC, spare SFP+). Ports 9 and 10
   are below the fold; `find` gives their refs (tagged radios are
   `ref_<base+3>` in a stride of 10 per port) and clicking by ref works.
3. Apply, wait for the spinner, confirm the new row (the table paginates at
   8 rows; `get_page_text` on page 2 is the reliable check).
4. Press **Save** in the top bar and wait for "Save Configuration Success".
   Without this the VLAN is lost at the switch's next reboot.

## 5. UniFi controller (https://unifi.s0.neet.dev)

Login: the owner signs in. Gotchas: deep links to settings pages render a
white page, so load `/manage/default/dashboard`, dismiss the "Upgrade to
UniFi OS Server" popup with Remind Me Later, then the gear icon at the
bottom of the sidebar opens Settings (its y coordinate depends on the
viewport height; screenshot first).

Network (Settings overview, Networks > Create New):
- Name = the dnsmasq tag, VLAN ID = the id. Router is fixed at
  Third-party Gateway.
- DHCP Guarding is prefilled with some other VLAN's router: **Clear** it,
  type the new router address, **Add**, then Create.

SSID (WiFi > Create New):
- Name, Network = the new network, all APs, all bands.
- Password: ask the owner, or when they say to generate one use
  `nix shell nixpkgs#diceware -c diceware -n 4 -d - --no-caps` and give it
  to them once in chat; it is stored nowhere else.
- Advanced > Manual, then Security Protocol **WPA3** (house standard; PMF
  becomes Required), **Client Device Isolation** on for guests and off
  where devices must see each other (work), and under Behavior Controls
  **MLO** on. Create / Apply Changes, then check the WiFi overview row
  shows the network, WPA3 and the MLO badge.

## 6. Deploy and verify

After the PR merges, deploy from a worktree on `origin/master` (never from
the main checkout, never from the unmerged branch; the `deploy` skill has
the rules):

```bash
git worktree add --detach <scratchpad>/master origin/master
cd <scratchpad>/master
nix build .#nixosConfigurations.leela.config.system.build.toplevel --no-link
deploy --remote-build --debug-logs --skip-checks .#leela
```

Then on the router (`ssh root@leela`, pipe a script into `bash -s`):

- `ip -4 -br addr show vlan-<name>` shows the router address, and
  `ip -d link show vlan-<name>` the right 802.1Q id.
- `nft list table inet gateway` contains the new interface (in
  `isolated_ifaces` for an isolated VLAN) and `nft list table inet fastpath`
  lists it in the flowtable devices.
- `systemctl is-active dnsmasq nftables nftables-fastpath systemd-networkd`
  all active, and the rendered dnsmasq config carries the new
  `dhcp-range=set:<name>,...`.
- Internet from the router still works (`curl -sS https://1.1.1.1`).

The client-side test (join the SSID, get a `192.168.<id>.x` lease, reach
the Internet, fail to reach `192.168.1.1` by SSH or any LAN host) is the
owner's; Claude cannot join wifi.

## 7. Record it

Update the `omada-switch-vlans` memory (VLAN list and trunk tagging) and
write or update the VLAN's own memory note with the SSID, the id, what was
verified and what is still pending.
