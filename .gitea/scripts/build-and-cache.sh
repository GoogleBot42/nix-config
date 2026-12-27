#!/usr/bin/env bash
set -euo pipefail

# Log in to Attic for the push below. Builds substitute from it through the
# Nix daemon, which has the cache and its credentials configured already.
attic login local "$ATTIC_ENDPOINT" "$ATTIC_TOKEN"

# The equivalent of `nix flake check --all-systems`: evaluate every machine,
# check and package for all systems, then build the machines and this system's
# checks. Each item is evaluated by its own short-lived process, because a
# single `nix flake check` keeps every machine's evaluation in memory (over
# 20 GB) for as long as the builds run.
system=$(nix config show system)

# Prints "<output>.<system>.<name>" for every entry of a per-system output.
list_items() {
  nix eval --raw ".#$1" --apply "output: with builtins; concatStringsSep \"\n\"
    (concatMap (system: map (name: \"$1.\${system}.\${name}\") (attrNames output.\${system}))
      (attrNames output))"
}

# Plain assignments, so that a failure to list an output stops the script.
machines=$(nix eval --raw .#nixosConfigurations --apply \
  'x: with builtins; concatStringsSep "\n" (map (name: "nixosConfigurations.${name}.config.system.build.toplevel") (attrNames x))')
checks=$(list_items checks)
packages=$(list_items packages)

to_build=()
to_push=()
for item in $machines $checks $packages; do
  echo "Evaluating $item"
  drv=$(nix eval --raw --show-trace ".#$item.drvPath")
  case "$item" in
    # The workspace guests are pushed with the machines because no machine's
    # closure contains them.
    nixosConfigurations.* | "checks.$system.workspace-guests")
      to_build+=("$drv^*")
      to_push+=("$drv^*")
      ;;
    "checks.$system."*)
      to_build+=("$drv^*")
      ;;
  esac
done

echo "Building ${#to_build[@]} items"
nix build --no-link --print-build-logs --log-format bar-with-logs "${to_build[@]}"

# Push the full runtime closures. attic skips paths already cached or
# available upstream; a missing path, however small, forces clients to
# rebuild its parent derivation.
roots=$(nix build --no-link --print-out-paths "${to_push[@]}")
echo "Pushing ${#to_push[@]} roots:"
echo "$roots"
echo "$roots" | xargs attic push -j 8 local:nixos
