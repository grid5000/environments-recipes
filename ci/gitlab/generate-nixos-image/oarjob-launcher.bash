#!/bin/bash
#OAR -n generate-nixos-image
#OAR -l nodes=1,walltime=1:00
#OAR -O OAR.%jobid%.stdout
#OAR -E OAR.%jobid%.stderr
#OAR -t exotic

set -euo pipefail

echo "Job started on $(hostname -f)"

echo "Installing nix on standard environment..."
# We need super user rights to mount tmpfs and install nix
sudo-g5k
# There may not be enough space in / but we make sure to select a cluster that has enough of RAM for a tmpfs
sudo mkdir -p /nix
sudo mount -t tmpfs -o size=32G tmpfs /nix
curl --proto '=https' --tlsv1.2 -L https://nixos.org/nix/install | sh -s -- --daemon
source /etc/profile.d/nix.sh

echo "Running build script..."
# Remove previous result symlink if any
rm -f result
bash build-image.bash

# Load CI variables from .env file
source .env

TARGET_DIR="$HOME/public/environments/pipelines/$CI_PIPELINE_ID-$CI_COMMIT_SHORT_SHA"

# Remove old environments : files and empty directories older than 14 days
echo "Removing old environments..."
ssh ajenkins@nancy 'find public/environments/pipelines/ -type f -mtime +14 -print -delete'
ssh ajenkins@nancy 'find public/environments/pipelines/ -type d -mtime +14 -empty -print -delete'

echo "Copying environment to home ($TARGET_DIR) directory of ajenkins@nancy..."
ssh ajenkins@nancy "mkdir -p $TARGET_DIR"
# -L (a.k.a. --copy-links) is required because the build output is a symlink to the Nix store,
# which lives on the /nix tmpfs mount; without -L rsync would just copy the dangling link.
rsync -rLv result/ ajenkins@nancy:"$TARGET_DIR/"

# If the pipeline was triggered with a custom postinstall branch
# (CUSTOM_POSTINSTALL_BRANCH, propagated down as POSTINSTALL_FILE),
# regenerate the dsc to point at that branch's postinstall archive.
if [ -n "${POSTINSTALL_FILE:-}" ]; then
    CUSTOM_POSTINSTALL_URL="http://public.nancy.grid5000.fr/~ajenkins/environments/pipelines/$POSTINSTALL_FILE"
    echo "Creating a dsc with a custom postinstall script"
    cp "result/$ENV_NAME.dsc" "$ENV_NAME-custom-postinstall.dsc"
    sed -i "s|archive: .*|archive: $CUSTOM_POSTINSTALL_URL|" "$ENV_NAME-custom-postinstall.dsc"
    cat "$ENV_NAME-custom-postinstall.dsc"
    scp "$ENV_NAME-custom-postinstall.dsc" ajenkins@nancy:"$TARGET_DIR/$ENV_NAME-custom-postinstall.dsc"
fi
