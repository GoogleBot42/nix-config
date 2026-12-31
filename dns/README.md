DNS management
==============

Source of truth:
- dns/domains.nix: inventory of DigitalOcean-managed zones
- dns/zones.nix: declarative records reviewed in PRs

Bootstrap/import flow:
1. Add or remove managed domains in dns/domains.nix.
2. Run the "Import DigitalOcean DNS" workflow from Gitea.
3. The workflow snapshots live DNS from DigitalOcean into dns/zones.nix on a branch and opens a PR against master.
4. Review/merge the PR.
5. Normal DNS PRs validate by building the `.#dnscontrolConfig` flake output and showing a before/after diff of the rendered config relative to the PR base.
6. Merging applies the change: the "Push DigitalOcean DNS" workflow runs on every push to master that touches `dns/*.nix`, itself or `.gitea/scripts/dns/`. Pull requests never change live DNS.

Safety gates:
- PRs and master pushes build the `.#dnscontrolConfig` flake output without provider credentials.
- The push workflow runs the same checks as the pull request (`.gitea/scripts/dns/check-dnsconfig.sh`) in the same job, before the credentials are written, and stops if one fails.
- Pull request runs also print a before/after diff of the rendered dnscontrol config, so reviewers can inspect the proposed DNSControl changes without DigitalOcean API access. During the renderer-introduction PR, the workflow uses the PR's renderer to render the base branch's existing dns/zones.nix, so unchanged DNS values show as a no-op instead of as a wholly new generated file.
- Gitea 1.26.x does not provide a GitHub-style protected environment approval gate for Actions jobs; the documented Gitea Actions compatibility table says `jobs.<job_id>.environment` is ignored by Gitea Actions.
- So the review of the pull request is the approval. Its diff compares two rendered configs, not the live zones: when live DNS may have drifted, run "Preview DigitalOcean DNS" before merging. It shows what master would change.
- The push workflow applies the master of the moment, not the commit that started it, so that a run that waited or is run again does not put back older records.
- A record that exists only in DigitalOcean is deleted by the next push, whatever that push was for. Add it to dns/zones.nix first if it is to stay.

After bootstrap:
- dns/zones.nix can be hand-maintained as ordinary Nix, including local let-bound variables/helpers to reduce repetition.
- Re-running the import workflow will regenerate a flat snapshot and overwrite those manual cleanups.

Required Gitea Actions secrets:
- DIGITALOCEAN_TOKEN: token with read/write access to domain records for preview/apply
- PUSH_TOKEN: token able to push branches and create pull requests in this repo

After merging a DNS change:
- Read the log of the "Push DigitalOcean DNS" run: it lists every record created, modified and deleted.
- To apply master again without a commit (after a failed run, or to undo changes made by hand in DigitalOcean), run "Preview DigitalOcean DNS", review it, then run "Push DigitalOcean DNS" by hand.
