#!/usr/bin/env bash
# Refuse a rendered dnscontrol config that is broken or lacks what must always
# be there. Needs no provider credentials.
set -euo pipefail

config=${1:?usage: check-dnsconfig.sh DNSCONFIG}

test -s "$config"
grep -F 'D("runyan.org", REG_NONE,' "$config"
grep -F 'D("neet.dev", REG_NONE,' "$config"
grep -F 'MX("@", 10, "mail.neet.dev."' "$config"
test "$(grep -Fc 'CNAME("autoconfig", "mail.neet.dev.", TTL(300))' "$config")" -eq 2
test "$(grep -Fc 'SRV("_imaps._tcp", 0, 1, 993, "mail.neet.dev.", TTL(300))' "$config")" -eq 2
test "$(grep -Fc 'SRV("_submission._tcp", 0, 1, 587, "mail.neet.dev.", TTL(300))' "$config")" -eq 2
grep -F 'NAMESERVER_TTL(1800)' "$config"

nix shell nixpkgs#dnscontrol -c dnscontrol check --config "$config"
