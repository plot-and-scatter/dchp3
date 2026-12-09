#!/usr/bin/bash
# Serve the EXISTING staging build. Never installs or builds — safe to run
# from a boot unit. Deploys happen only via deploy.sh.
set -euo pipefail
# /opt/node-current is a link to the Node version in use; update-node.sh keeps
# it. Where that has not run yet there is no link, so use the newest version
# folder under /opt instead.
node_bin=/opt/node-current/bin
if [ ! -x "${node_bin}/node" ]; then
  node_bin=$(printf '%s\n' /opt/node-v*-linux-x64/bin | sort -V | tail -1)
fi
export PATH=${node_bin}:${PATH}
cd /var/www/dchp3-staging
set -a; source .env.staging; set +a
exec npx react-router-serve ./build/server/index.js
