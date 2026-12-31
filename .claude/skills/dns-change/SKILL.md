---
name: dns-change
description: Change public DNS records for the fleet (DigitalOcean-hosted zones). Use when adding, editing, or removing A/AAAA/CNAME/MX/TXT records or onboarding a new domain.
---

# DNS Change

DNS is Nix data rendered to a `dnscontrol` config and applied to
DigitalOcean. Merging to `master` applies it, with no step in between.

## 1. Edit the zone data

- Zones DigitalOcean manages: `dns/domains.nix`. Records: `dns/zones.nix`
  (hand-maintained Nix; helpers `mkA`/`mkAAAA`/`mkCNAME`/`mkMX`/`mkTXT`).
  `dns/render.nix` renders it to the `.#dnscontrolConfig` flake output.
- Sanity-check: `nix build .#dnscontrolConfig --no-link`.
- Open a PR. `.gitea/workflows/dns-validation.yaml` ("DigitalOcean DNS")
  auto-runs on PRs touching `dns/**` and logs a before/after diff of the
  rendered dnscontrol config — read it before merging.
- That diff compares two rendered configs, not the live zones. A record that
  exists only in DigitalOcean is deleted by the next push. If live DNS may
  have drifted, dispatch **"Preview DigitalOcean DNS"**
  (`.gitea/workflows/dns-preview.yaml`, read-only) before merging: it logs
  what the current `master` would change, which should be nothing.

## 2. Merge

**"Push DigitalOcean DNS"** (`.gitea/workflows/dns-push.yaml`) runs on every
push to `master` that touches `dns/*.nix`, itself or `.gitea/scripts/dns/`. It
renders `master`, repeats the checks of the pull request and runs
`dnscontrol push`. Read its log for the CREATE/MODIFY/DELETE lines.

## 3. Applying by hand

To apply `master` again without a commit, dispatch the preview, read it, then
dispatch the push: from the Gitea web UI (Actions tab → workflow → "Run
workflow" on `master`) or with
`POST .../actions/workflows/dns-preview.yaml/dispatches` and the body
`{"ref":"master"}`, which answers 204. `tea` has no Actions support.

## 4. Verify propagation

Don't use local `dig`/`resolvectl` — the local resolver caches stale
answers. Query DNS-over-HTTPS directly:

```sh
curl -s -H 'accept: application/dns-json' \
  'https://cloudflare-dns.com/dns-query?name=example.neet.dev&type=A'
```

## 5. Break-glass: Gitea is down

Render locally (`nix build .#dnscontrolConfig --no-link`, copy the store
path to `dnsconfig.js`), decrypt agenix secret
`digitalocean-dns-credentials.age` (in the private `nix-config-secrets` repo), and build a `creds.json` like
`.gitea/scripts/dns/write-creds-json.sh`:
`{"digitalocean": {"TYPE": "DIGITALOCEAN", "token": "<token>"}}` (the agenix
secret is a lego env-file, `DO_AUTH_TOKEN=...` — pull the token value out of
it). Then `nix shell nixpkgs#dnscontrol -c dnscontrol push --creds
creds.json --config dnsconfig.js`. Delete `creds.json` afterward.

Corrected from brief: this secret is not user-key-only. Per
`secrets/secrets.nix`, `digitalocean-dns-credentials.age` is granted to the
`dns-challenge` role, currently `s0`, `fry`, and `kif` — plus your personal
keys, since every role in `secrets.nix` implicitly includes `userKeys`. It
is not readable by the Gitea Actions runner or any bot identity.
