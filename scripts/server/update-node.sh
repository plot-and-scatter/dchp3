#!/usr/bin/bash
# Move the four sites to a newer Node.js of the same major version.
#
#   sudo dchp3-update-node            the newest 22.x
#   sudo dchp3-update-node 22.23.5    that version
#
# Node is not installed from a Red Hat package here. Each version is the
# official download, unpacked under /opt, and /opt/node-current is a link to
# the one in use. The start scripts and deploy.sh put /opt/node-current/bin on
# the PATH, so changing the link and restarting is the whole update: nothing
# is rebuilt and no file in the repository changes.
#
# What this does, in order:
#   1. downloads the version and compares it with the checksum nodejs.org
#      publishes (this catches a damaged download; it is not a check of the
#      release signature),
#   2. unpacks it under /opt and runs it once,
#   3. points /opt/node-current at it,
#   4. restarts staging, production, dchp1 and dchp2 one at a time, waiting
#      for each to answer before the next. If one does not answer, the link
#      goes back to the previous version and the restarted sites are
#      restarted again on it,
#   5. deletes the Node folders under /opt that nothing uses any more.
#
# Only within one major version. A new major version can need the packages
# rebuilt, which is a deploy, and should be tried on staging first.
#
# The first run from somewhere else (a copy in a home folder, say) installs
# this file as /usr/local/sbin/dchp3-update-node.
set -euo pipefail

readonly MAJOR=22
readonly OPT=/opt
readonly LINK=${OPT}/node-current
readonly DIST=https://nodejs.org/dist
readonly INSTALLED=/usr/local/sbin/dchp3-update-node

# name:unit:address to ask after a restart. Staging first: if the new Node
# cannot serve this code, staging is where to find out.
readonly SITES=(
  "staging:dchp3-staging:http://localhost:8081/"
  "production:dchp3-remix-server:http://localhost:3000/"
  "dchp1:dchp3-archive@dchp1:http://localhost:3011/dchp1/"
  "dchp2:dchp3-archive@dchp2:http://localhost:3012/dchp2/"
)

# The files that decide which Node runs. The copies of these scripts inside
# the production and archive trees are not listed: nothing runs them.
readonly USED_SCRIPTS=(
  /usr/local/sbin/dchp3-deploy
  /usr/local/sbin/dchp3-start-production.sh
  /usr/local/sbin/dchp3-start-archive.sh
  /var/www/dchp3-staging/scripts/server/start-staging.sh
)

# The staging start script is a tracked file in its tree. Editing it there
# would make the next staging deploy refuse to run, so it is never rewritten
# here; a deploy of staging brings the new one.
readonly REWRITABLE_SCRIPTS=(
  /usr/local/sbin/dchp3-deploy
  /usr/local/sbin/dchp3-start-production.sh
  /usr/local/sbin/dchp3-start-archive.sh
)

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo."
  exit 1
fi

# ---- which version --------------------------------------------------------

version="${1:-}"
version="${version#v}"

if [ -z "${version}" ]; then
  # The checksum list of the newest release names its files, and so its version.
  list=$(curl -fsSL "${DIST}/latest-v${MAJOR}.x/SHASUMS256.txt") || list=""
  if [[ "${list}" =~ node-v(${MAJOR}\.[0-9]+\.[0-9]+)-linux-x64\.tar\.xz ]]; then
    version="${BASH_REMATCH[1]}"
  fi
  if [ -z "${version}" ]; then
    echo "Could not read the newest ${MAJOR}.x version from nodejs.org. Aborted."
    exit 1
  fi
fi

if ! [[ "${version}" =~ ^${MAJOR}\.[0-9]+\.[0-9]+$ ]]; then
  echo "'${version}' is not a ${MAJOR}.x.y version. This script stays within"
  echo "Node ${MAJOR}; see the comment at the top of it."
  exit 1
fi

readonly NAME="node-v${version}-linux-x64"
readonly TARGET="${OPT}/${NAME}"

# ---- what is in use now ---------------------------------------------------

# The Node program a unit's main process is running, e.g.
# /opt/node-v22.23.4-linux-x64/bin/node. Empty if the unit is not running.
node_of_unit() {
  local pid
  pid=$(systemctl show -p MainPID --value "$1")
  if [ -n "${pid}" ] && [ "${pid}" != "0" ]; then
    readlink "/proc/${pid}/exe" 2>/dev/null || true
  fi
}

# What to go back to if a site does not come up on the new version.
previous=""
if [ -L "${LINK}" ]; then
  previous=$(basename "$(readlink -f "${LINK}")")
elif [ -e "${LINK}" ]; then
  echo "${LINK} exists and is not a link. Look at it first. Aborted."
  exit 1
else
  # Before the link existed, the scripts named a version folder directly.
  previous=$(grep -m1 -ohE 'node-v[0-9.]+-linux-x64' \
    /usr/local/sbin/dchp3-start-production.sh 2>/dev/null) || previous=""
fi

echo "Node ${version}"
echo "  in use now: ${previous:-unknown}"
echo
for site in "${SITES[@]}"; do
  IFS=: read -r site_name unit _ <<< "${site}"
  printf "  %-11s %s\n" "${site_name}" "$(node_of_unit "${unit}")"
done
echo

# ---- download, check, unpack ----------------------------------------------

if [ -x "${TARGET}/bin/node" ]; then
  echo "${TARGET} is already unpacked."
else
  work=$(mktemp -d "${OPT}/.node-update.XXXXXX")
  trap 'rm -rf "${work}"' EXIT

  echo "Downloading ${NAME}.tar.xz"
  curl -fsSL -o "${work}/${NAME}.tar.xz" "${DIST}/v${version}/${NAME}.tar.xz"
  curl -fsSL -o "${work}/SHASUMS256.txt" "${DIST}/v${version}/SHASUMS256.txt"

  # Exactly one line of the list is about this file; check against that one.
  expected=$(grep -E "  ${NAME}\.tar\.xz\$" "${work}/SHASUMS256.txt") || expected=""
  if [ -z "${expected}" ]; then
    echo "nodejs.org's checksum list has no line for ${NAME}.tar.xz. Aborted."
    exit 1
  fi
  (cd "${work}" && echo "${expected}" | sha256sum --check --quiet -)
  echo "Checksum matches."

  # Owned by root, whatever user id the download was packed with.
  tar -xf "${work}/${NAME}.tar.xz" -C "${work}" --no-same-owner
  reported=$("${work}/${NAME}/bin/node" --version)
  if [ "${reported}" != "v${version}" ]; then
    echo "The unpacked Node says ${reported}, expected v${version}. Aborted."
    exit 1
  fi
  mv "${work}/${NAME}" "${TARGET}"
  echo "Unpacked to ${TARGET}."
fi
echo

# ---- confirm --------------------------------------------------------------

to_restart=""
for site in "${SITES[@]}"; do
  IFS=: read -r site_name unit _ <<< "${site}"
  if [ "$(node_of_unit "${unit}")" != "${TARGET}/bin/node" ]; then
    to_restart+=" ${site_name}"
  fi
done

if [ -z "${to_restart}" ]; then
  echo "All four sites already run ${version}. Nothing to restart."
else
  echo "Next: point ${LINK} at ${NAME} and restart, one at a time:"
  echo " ${to_restart}"
  echo "Each is unavailable for a few seconds."
  read -r -p "Go ahead? [y/N] " reply
  case "${reply}" in
    y | Y) ;;
    *)
      echo "Aborted. ${TARGET} stays unpacked; nothing uses it."
      exit 1
      ;;
  esac
fi

# ---- switch ---------------------------------------------------------------

# Made under another name and moved into place, so there is no moment at
# which the link is missing.
point_link_at() {
  ln -s "$1" "${OPT}/.node-current.new"
  mv -T "${OPT}/.node-current.new" "${LINK}"
}

point_link_at "${NAME}"

# One-time change on a server whose installed scripts still name a version
# folder: make them use the link. Later runs find nothing to change.
for script in "${REWRITABLE_SCRIPTS[@]}"; do
  if [ -f "${script}" ] && grep -qE "${OPT}/node-v[0-9.]+-linux-x64/bin" "${script}"; then
    sed -i -E "s#${OPT}/node-v[0-9.]+-linux-x64/bin#${LINK}/bin#" "${script}"
    echo "Changed ${script} to use ${LINK}."
  fi
done

if [ "$(readlink -f "$0")" != "${INSTALLED}" ]; then
  install -o root -g root -m 700 "$0" "${INSTALLED}"
  echo "Installed this script as ${INSTALLED}."
fi
echo

# ---- restart, one at a time ------------------------------------------------

answers() {
  local tries=0
  until curl -fsS -o /dev/null "$1" 2>/dev/null; do
    tries=$((tries + 1))
    if [ "${tries}" -ge 30 ]; then
      return 1
    fi
    sleep 2
  done
}

restarted=()
not_switched=()

for site in "${SITES[@]}"; do
  IFS=: read -r site_name unit url <<< "${site}"

  if [ "$(node_of_unit "${unit}")" = "${TARGET}/bin/node" ]; then
    printf "  %-11s already on %s, not restarted\n" "${site_name}" "${version}"
    continue
  fi

  restarted+=("${unit}")
  if ! systemctl restart "${unit}" || ! answers "${url}"; then
    echo
    echo "================ ${site_name} did not answer on ${url} ================"
    if [ -n "${previous}" ] && [ -x "${OPT}/${previous}/bin/node" ]; then
      echo "Going back to ${previous}."
      point_link_at "${previous}"
      for unit_back in "${restarted[@]}"; do
        systemctl restart "${unit_back}" || true
      done
      echo "Restarted on ${previous}: ${restarted[*]}"
      echo "Check each site by hand. ${TARGET} is left in place."
    else
      echo "No earlier version is known to go back to. ${LINK} still points"
      echo "at ${NAME}. Look at: journalctl -u ${unit} -n 50"
    fi
    exit 1
  fi

  now=$(node_of_unit "${unit}")
  if [ "${now}" = "${TARGET}/bin/node" ]; then
    printf "  %-11s answers, on %s\n" "${site_name}" "${version}"
  else
    printf "  %-11s answers, but is running %s\n" "${site_name}" "${now:-a Node this script could not identify}"
    not_switched+=("${site_name}")
  fi
done
echo

if [ "${#not_switched[@]}" -gt 0 ]; then
  echo "Not switched: ${not_switched[*]}"
  echo "Its start script still names a version folder. For staging that"
  echo "script comes with the code: deploy staging from a branch that has the"
  echo "${LINK} line, then run this again."
  echo
fi

# ---- delete what nothing uses ----------------------------------------------

in_use() {
  local name=$1 script exe
  for script in "${USED_SCRIPTS[@]}"; do
    if [ -f "${script}" ] && grep -q "${name}" "${script}"; then
      echo "named in ${script}"
      return 0
    fi
  done
  for exe in /proc/[0-9]*/exe; do
    case "$(readlink "${exe}" 2>/dev/null || true)" in
      "${OPT}/${name}/"*)
        echo "a running process uses it"
        return 0
        ;;
    esac
  done
  return 1
}

# A site whose Node could not be read may be running from any of the
# folders, so in that case none is offered for deletion.
unreadable=no
for site in "${SITES[@]}"; do
  IFS=: read -r _ unit _ <<< "${site}"
  if [ -z "$(node_of_unit "${unit}")" ]; then
    unreadable=yes
  fi
done
if [ "${unreadable}" = "yes" ]; then
  echo "Could not read which Node every site is running, so no old folder is"
  echo "deleted. ${LINK} -> $(readlink "${LINK}")"
  exit 1
fi

to_delete=()
for dir in "${OPT}"/node-v*-linux-x64; do
  [ -d "${dir}" ] || continue
  [ "${dir}" = "${TARGET}" ] && continue
  if reason=$(in_use "$(basename "${dir}")"); then
    echo "Keeping ${dir}: ${reason}."
  else
    to_delete+=("${dir}")
  fi
done
for file in "${OPT}"/node-v*-linux-x64.tar.xz; do
  [ -f "${file}" ] || continue
  to_delete+=("${file}")
done

if [ "${#to_delete[@]}" -gt 0 ]; then
  echo "No longer used:"
  printf "  %s\n" "${to_delete[@]}"
  read -r -p "Delete these? [y/N] " reply
  case "${reply}" in
    y | Y)
      rm -rf -- "${to_delete[@]}"
      echo "Deleted."
      ;;
    *) echo "Left in place." ;;
  esac
fi

echo
echo "Done. ${LINK} -> $(readlink "${LINK}")"
