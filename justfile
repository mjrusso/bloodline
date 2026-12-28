# Run these in `nix develop`.

default:
    @just --list

# Install Hex and Rebar into .nix-mix, and fetch the dependencies.
deps:
    mix local.hex --if-missing --force
    mix local.rebar --if-missing --force
    mix deps.get
    blood pkg fetch

dev:
    iex -S mix

test *args:
    mix test {{ args }}

# Run the tests written in Blood.
test-blood:
    blood test blood/terminal

# Run the README examples in a new Mix project and check its release.
test-readme:
    scripts/readme_test.sh

# Build the terminal program as the README's Nix section describes.
test-nix:
    nix flake check --print-build-logs

lint:
    nixpkgs-fmt --check flake.nix
    mix format --check-formatted
    mix deps.unlock --check-unused
    mix credo
    mix xref graph --format cycles --label compile-connected --fail-above 0
    blood lint

typecheck:
    blood check
    mix compile --warnings-as-errors
    mix dialyzer --format short

format:
    nixpkgs-fmt flake.nix
    mix format

docs:
    mix docs --warnings-as-errors

ci: lint typecheck docs test test-blood test-readme test-nix

# Update Blood to the newest version in blood-nix, and apply Blood's own migrations.
update-blood:
    #!/usr/bin/env bash
    set -euo pipefail
    nix flake update blood-nix
    old=$(just blood-version)
    new=$(nix eval --raw --impure --expr \
      '(builtins.fromJSON (builtins.readFile "${(builtins.getFlake (toString ./.)).inputs.blood-nix}/pkgs/releases.json")).default')
    if [[ "$old" == "$new" ]]; then
      echo "Blood $old is the newest version"
      exit
    fi
    sed -i "s/${old//./\\.}/$new/g" workspace.blood blood/workspace.blood README.md
    # These start new shells, which have the new version.
    nix develop .#ci -c blood rewrite --from "$old" --to "$new" --apply --allow-dirty
    nix develop .#ci -c blood pkg update
    (cd blood && nix develop ..#ci -c blood pkg update)
    echo "Blood $old -> $new"

# Print the version of Blood that workspace.blood pins.
blood-version:
    @sed -n 's/.*toolchain: "\(.*\)".*/\1/p' workspace.blood
