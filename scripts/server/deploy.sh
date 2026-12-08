#!/usr/bin/bash
# Deploy DCHP-3. Run by hand, watched.
#
#   dchp3-deploy staging [branch]
#   dchp3-deploy production
#   dchp3-deploy dchp1 | dchp2 [branch]
#   dchp3-deploy all
#   dchp3-deploy <site> --rollback <commit>
#
# "all" is the three public sites -- production (DCHP-3), then the DCHP-1 and
# DCHP-2 archives -- from main, one after the other, with one confirmation.
# Staging is not part of it.
#
# "--rollback" puts one site back on an earlier commit: it checks that commit
# out, then installs, builds, restarts and checks the site exactly as a deploy
# does. Every deploy prints the line to run. A plain deploy cannot do this,
# because it always moves the tree to the newest commit of its branch, and a
# checkout alone changes nothing a visitor sees: the site serves its last
# build until it is rebuilt and restarted. It does not undo database changes.
#
# One script for both, because two that had to be kept in step by hand did not
# stay in step: staging spent weeks without the rollback line, the confirmation
# and the health check that production had, and kept a swallowed restart error
# that production did not. The differences between the two are four values, and
# they are all at the top of this file.
#
# Staging offers a choice from the open pull requests, since trying a branch
# before it reaches main is what staging is for. Production deploys main and
# nothing else; the one exception is --rollback, to a commit named by hand.
#
# Install to /usr/local/sbin, NOT to either deployed tree. This rewrites the
# tree while running, and bash reads a script as it goes, so a copy running
# from inside the tree can be replaced underneath itself part-way through.
#
# Serving is start-staging.sh and start-production.sh. This is the only thing
# that installs or builds.

set -euo pipefail
# /opt/node-current is a link to the Node version in use; update-node.sh keeps
# it. Where that has not run yet there is no link, so use the newest version
# folder under /opt instead.
node_bin=/opt/node-current/bin
if [ ! -x "${node_bin}/node" ]; then
  node_bin=$(printf '%s\n' /opt/node-v*-linux-x64/bin | sort -V | tail -1)
fi
export PATH=${node_bin}:${PATH}

readonly REPO=plot-and-scatter/dchp3

environment="${1:-}"

usage() {
  echo "Usage: $(basename "$0") staging [branch]"
  echo "       $(basename "$0") production"
  echo "       $(basename "$0") dchp1 | dchp2 [branch]"
  echo "       $(basename "$0") all        (production, dchp1 and dchp2, from main)"
  echo "       $(basename "$0") <site> --rollback <commit>"
}

tree_for() {
  case "$1" in
    staging) echo /var/www/dchp3-staging ;;
    production) echo /var/www/dchp3 ;;
    dchp1) echo /var/www/dchp3-dchp1 ;;
    dchp2) echo /var/www/dchp3-dchp2 ;;
  esac
}

# All three public sites from main. Each one is an ordinary run of this script
# (same checks, same build, same health check), started from here with the
# question already answered. They run one after the other and stop at the
# first failure, so a build that breaks on production never reaches the
# archives. Production goes first for that reason.
if [ "${environment}" = "all" ]; then
  if [ -n "${2:-}" ]; then
    echo "'all' deploys main and takes no branch. For a branch, deploy one"
    echo "site at a time."
    exit 1
  fi

  readonly SITES=(production dchp1 dchp2)

  # The repository is public, so this needs no credentials.
  main_commit=$(git ls-remote "https://github.com/${REPO}.git" refs/heads/main | cut -c1-7)
  if [ -z "${main_commit}" ]; then
    echo "Could not read main from GitHub. Aborted."
    exit 1
  fi

  echo "Deploying main (${main_commit}) to all three public sites, in this order:"
  echo
  # One line per site for the end of the run: how to put it back.
  rollback=""
  for site in "${SITES[@]}"; do
    tree=$(tree_for "${site}")
    before=$(git -C "${tree}" rev-parse --short HEAD)
    printf "  %-11s %-22s now at %s\n" "${site}" "${tree}" "${before}"
    rollback+="  sudo $(basename "$0") ${site} --rollback ${before}"$'\n'
  done
  echo
  echo "Staging is not included."
  echo

  read -r -p "Pull, install, build and restart all three? [y/N] " reply
  case "${reply}" in
    y | Y) ;;
    *)
      echo "Aborted."
      exit 1
      ;;
  esac

  finished=""
  for site in "${SITES[@]}"; do
    echo
    echo "================ ${site} ================"
    echo
    # Production refuses a branch argument; the archives need one, or they ask.
    if [ "${site}" = "production" ]; then
      args=(production)
    else
      args=("${site}" main)
    fi
    if ! DCHP3_DEPLOY_CONFIRMED=yes "$0" "${args[@]}"; then
      not_started=""
      for other in "${SITES[@]}"; do
        case " ${finished} ${site} " in
          *" ${other} "*) ;;
          *) not_started+=" ${other}" ;;
        esac
      done
      echo
      echo "================ STOPPED: ${site} failed ================"
      echo "  deployed:    ${finished:- none}"
      echo "  failed:       ${site}"
      echo "  not started: ${not_started:- none}"
      echo
      echo "To put a site back on what it was serving before this run:"
      printf "%s" "${rollback}"
      exit 1
    fi
    finished+=" ${site}"
  done

  echo
  echo "================ all three deployed ================"
  for site in "${SITES[@]}"; do
    tree=$(tree_for "${site}")
    printf "  %-11s now at %s\n" "${site}" "$(git -C "${tree}" rev-parse --short HEAD)"
  done
  echo
  echo "To put a site back on what it was serving before this run:"
  printf "%s" "${rollback}"
  exit 0
fi

case "${environment}" in
  staging)
    readonly PORT=8081
    readonly UNIT=dchp3-staging
    readonly CHOOSE_BRANCH=yes
    ;;
  production)
    readonly PORT=3000
    readonly UNIT=dchp3-remix-server
    readonly CHOOSE_BRANCH=no
    ;;
  # The archive editions (docs/editions.md): the same code, each in its own
  # tree because DCHP_BASENAME is baked into the build, so one build cannot
  # serve two prefixes. A branch may be named, as for staging, so a preview
  # can run before the code is merged; with none named, choose 0) main.
  dchp1)
    readonly PORT=3011
    readonly UNIT=dchp3-archive@dchp1
    readonly CHOOSE_BRANCH=yes
    readonly ENV_FILE=.env.dchp1
    ;;
  dchp2)
    readonly PORT=3012
    readonly UNIT=dchp3-archive@dchp2
    readonly CHOOSE_BRANCH=yes
    readonly ENV_FILE=.env.dchp2
    ;;
  *)
    usage
    exit 1
    ;;
esac

TREE=$(tree_for "${environment}")
readonly TREE

cd "${TREE}"

# A checkout overwrites tracked files, so local edits to them are about to be
# lost. Untracked files are left alone by a checkout, and both trees hold one
# that belongs there -- .env.staging, .env.production -- so they are not
# counted.
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "Tracked files have been edited in ${TREE}. Deal with those first:"
  git status --short --untracked-files=no
  exit 1
fi

previous_branch=$(git rev-parse --abbrev-ref HEAD)
previous_commit=$(git rev-parse --short HEAD)

echo "Deploying ${environment}"
echo "  tree:     ${TREE}"
echo "  node:     $(node --version) (from $(command -v node))"
echo "  current:  ${previous_branch} at ${previous_commit}"
echo "  rollback: sudo $(basename "$0") ${environment} --rollback ${previous_commit}"
echo

git fetch --quiet --prune origin

# Everything after the tree is on the commit to serve. Shared by a deploy and
# a rollback, so a rollback is built and checked the same way.
build_and_restart() {
  npm ci --include=dev
  npx prisma generate

  # An archive's prefix (DCHP_BASENAME) is read at build time by Vite and
  # React Router, so it is taken from the env file before the build. Only that
  # one value: sourcing the whole file would collide with this script's own
  # read-only PORT. Production and staging build at the root and need nothing.
  if [ -n "${ENV_FILE:-}" ]; then
    DCHP_BASENAME=$(grep -E '^DCHP_BASENAME=' "${ENV_FILE}" | cut -d= -f2- | tr -d "\"'")
    export DCHP_BASENAME
    echo "  prefix:   ${DCHP_BASENAME:-/}"
  fi

  npm run build

  # No `|| true` anywhere below. A restart that fails, or a site that does not
  # answer afterwards, is exactly what this is here to notice.
  systemctl restart "${UNIT}"

  sleep 5
  curl -fsS -o /dev/null "http://localhost:${PORT}${DCHP_BASENAME:-}/"

  echo
  echo "${environment} is serving on :${PORT}"
  echo "  branch:   $(git rev-parse --abbrev-ref HEAD)"
  echo "  commit:   $(git rev-parse --short HEAD) $(git log -1 --format=%s)"
}

# Back to an earlier commit. Allowed on production too: the rule that
# production takes only main is about what goes forward, and the commit named
# here is one the site has already served.
if [ "${2:-}" = "--rollback" ]; then
  commit="${3:-}"
  if [ -z "${commit}" ]; then
    echo "Name the commit to go back to, as printed by the deploy:"
    echo "  $(basename "$0") ${environment} --rollback <commit>"
    exit 1
  fi
  if ! git cat-file -e "${commit}^{commit}" 2>/dev/null; then
    echo "No commit '${commit}' in ${TREE}. Aborted."
    exit 1
  fi
  target=$(git rev-parse --short "${commit}^{commit}")

  echo "  rolling back to: ${target} $(git log -1 --format=%s "${target}")"
  if [ "${target}" = "${previous_commit}" ]; then
    echo "                   (the commit already checked out; this rebuilds it)"
  fi
  echo "  Database changes are not undone."
  echo

  read -r -p "Check out ${target}, install, build and restart ${environment}? [y/N] " reply
  case "${reply}" in
    y | Y) ;;
    *)
      echo "Aborted."
      exit 1
      ;;
  esac

  # Detached: this is a commit, not a branch. The next ordinary deploy puts
  # the tree back on its branch.
  git checkout --detach "${target}"
  build_and_restart
  exit 0
fi

branch="${2:-}"

if [ "${CHOOSE_BRANCH}" = "no" ]; then
  if [ -n "${branch}" ]; then
    echo "Production deploys main and nothing else. To go back to a commit it"
    echo "has served before: $(basename "$0") production --rollback <commit>"
    exit 1
  fi
  branch=main
fi

if [ -z "${branch}" ]; then
  # No credentials: the repository is public. Node parses the response because
  # Node is already on the PATH and jq may not be installed.
  prs=$(node --input-type=module -e '
    const url =
      "https://api.github.com/repos/'"${REPO}"'/pulls?state=open&per_page=50"
    try {
      const res = await fetch(url, {
        headers: { "user-agent": "dchp3-deploy" },
      })
      if (!res.ok) process.exit(1)
      for (const pr of await res.json()) {
        console.log([pr.number, pr.head.ref, pr.title].join("\t"))
      }
    } catch {
      process.exit(1)
    }
  ' 2>/dev/null) || prs=""

  echo "What would you like to deploy?"
  echo
  echo "   0) main"

  n=0
  declare -a refs=("main")
  while IFS=$'\t' read -r number ref title; do
    [ -z "${ref}" ] && continue
    n=$((n + 1))
    refs+=("${ref}")
    printf "  %2d) %-42s #%s %s\n" "${n}" "${ref}" "${number}" "${title}"
  done <<< "${prs}"

  if [ "${n}" -eq 0 ]; then
    echo
    echo "  (no open pull requests found, or GitHub could not be reached)"
  fi

  echo
  read -r -p "Number, or a branch name: " choice

  if [[ "${choice}" =~ ^[0-9]+$ ]] && [ "${choice}" -le "${n}" ]; then
    branch="${refs[${choice}]}"
  elif [ -n "${choice}" ]; then
    branch="${choice}"
  else
    echo "Nothing chosen. Aborted."
    exit 1
  fi
fi

if ! git rev-parse --verify --quiet "origin/${branch}" >/dev/null; then
  echo "No branch called '${branch}' on origin. Aborted."
  exit 1
fi

target=$(git rev-parse --short "origin/${branch}")

echo
echo "  deploying: ${branch} at ${target}"
if [ "${target}" = "${previous_commit}" ]; then
  echo "             (already what is deployed)"
fi
echo

# "all" has already asked, once, for the three sites together.
if [ "${DCHP3_DEPLOY_CONFIRMED:-}" != "yes" ]; then
  read -r -p "Pull, install, build and restart ${environment}? [y/N] " reply
  case "${reply}" in
    y | Y) ;;
    *)
      echo "Aborted."
      exit 1
      ;;
  esac
fi

# -B rather than checkout-then-pull: it lands exactly on the remote branch
# whether or not a local one exists and whether or not it has diverged. Neither
# tree is somewhere to keep local commits.
git checkout -B "${branch}" "origin/${branch}"

build_and_restart
