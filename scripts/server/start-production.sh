#!/usr/bin/bash
# Serve the EXISTING production build. Never installs and never builds, so it
# is safe for the boot unit to run unattended: no npm registry dependency, no
# build-sized memory spike, and a tree that cannot build still comes back up.
#
# Installing and building is deploy.sh's job, run by hand.
set -euo pipefail
# /opt/node-current is a link to the Node version in use; update-node.sh keeps
# it. Where that has not run yet there is no link, so use the newest version
# folder under /opt instead.
node_bin=/opt/node-current/bin
if [ ! -x "${node_bin}/node" ]; then
  node_bin=$(printf '%s\n' /opt/node-v*-linux-x64/bin | sort -V | tail -1)
fi
export PATH=${node_bin}:${PATH}

# The npm script, not a server binary by name, so this serves whichever tree
# is checked out: `remix-serve build` on the tree production runs today,
# `react-router-serve ./build/server/index.js` after the upgrade to main.
cd /var/www/dchp3
exec npm run start-shell
