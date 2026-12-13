# Lockfile utils
.PHONY: update-lockfile
update-lockfile:
	nix flake update --commit-lock-file

.PHONY: update-lockfile-without-commit
update-lockfile-without-commit:
	nix flake update

# Agenix utils
#
# The .age files live in the private nix-config-secrets repo (the `secrets`
# flake input); the recipient rules stay in secrets/secrets.nix here. These
# targets work in a checkout of that repo, by default the sibling of the main
# checkout, then commit, push and bump the input in flake.lock.
SECRETS_DIR ?= $(abspath $(shell git rev-parse --path-format=absolute --git-common-dir)/../../nix-config-secrets)
# agenix resolves secret paths against the directory of its rules file, so a
# stub in the secrets checkout imports the rules from here.
AGENIX_RULES = $(SECRETS_DIR)/agenix-rules.nix
AGENIX = cd $(SECRETS_DIR) && git pull --ff-only && echo 'import $(CURDIR)/secrets/secrets.nix' > $(AGENIX_RULES) && AGENIX_RULES=$(AGENIX_RULES) agenix-keepassxc
SECRET_ARG = $(filter-out $@,$(MAKECMDGOALS))

.PHONY: edit-secret
edit-secret:
	$(AGENIX) -e $(SECRET_ARG)
	$(MAKE) publish-secrets

# Print a secret (ex: 'restic-password.age') to the terminal.
.PHONY: view-secret
view-secret:
	@$(AGENIX) -d $(SECRET_ARG)

.PHONY: rekey-secrets
rekey-secrets:
	$(AGENIX) -r
	$(MAKE) publish-secrets

# Rekey a single secret (ex: 'attic-netrc.age') after changing its recipients.
# agenix -r is just EDITOR=: agenix -e for every secret; this does one file.
.PHONY: rekey-secret
rekey-secret:
	export EDITOR=: && $(AGENIX) -e $(SECRET_ARG)
	$(MAKE) publish-secrets

# Commit and push whatever changed in the secrets checkout, then point
# flake.lock at it.
.PHONY: publish-secrets
publish-secrets:
	git -C $(SECRETS_DIR) add -A
	git -C $(SECRETS_DIR) diff --cached --quiet || git -C $(SECRETS_DIR) commit -m "Update secrets"
	git -C $(SECRETS_DIR) push
	nix flake update secrets

# NixOS utils
.PHONY: clean-old-nixos-profiles
clean-old-nixos-profiles:
	doas nix-collect-garbage -d

# Garbage Collect
.PHONY: gc
gc:
	nix store gc

# Update a flake input by name (ex: 'nixpkgs')
.PHONY: update-input
update-input:
	nix flake update $(filter-out $@,$(MAKECMDGOALS))

# Build Custom Install ISO
.PHONY: iso
iso:
	nix build .#packages.x86_64-linux.iso

# Build Custom kexec image
.PHONY: kexec-img
kexec-img:
	nix build .#packages.x86_64-linux.kexec

# Deploy a host by name (ex: 's0') but don't activate
.PHONY: deploy
deploy:
	deploy --remote-build --boot --debug-logs --skip-checks .#$(filter-out $@,$(MAKECMDGOALS))

# Deploy a host by name (ex: 's0')
.PHONY: deploy-activate
deploy-activate:
	deploy --remote-build --debug-logs --skip-checks .#$(filter-out $@,$(MAKECMDGOALS))
# The targets above take their argument as a second goal; without this rule
# make runs the recipe and then fails with "No rule to make target".
%:
	@:
