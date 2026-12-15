#!/bin/bash

set -euo pipefail

source .env
for var in GENERATED_ENV_VERSION CI_PIPELINE_ID CI_COMMIT_SHORT_SHA CI_COMMIT_SHA; do
    # Use bash indirect expansion to get the value of the variable named by $var, and replace its literal name (e.g. $CI_COMMIT_SHA) in the nix files.
    sed -i "s/\$${var}/${!var}/g" configuration.nix g5k-image.nix
done

# First generate the flake.lock file otherwise it will not be included in the generated tarball
nix --extra-experimental-features 'nix-command flakes' flake update
nix --extra-experimental-features 'nix-command flakes' build .#g5k-image
