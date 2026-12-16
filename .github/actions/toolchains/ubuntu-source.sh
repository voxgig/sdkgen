#!/usr/bin/env bash
# Updates apt's package lists and makes sure it has a candidate for each
# package named. Some runner images ship an empty Ubuntu source, and apt then
# reads only the other sources: that one state is repaired, and no other.
# A source that refuses the update fails apt-get though the others answered,
# so the update's status is reported and the candidates decide.

set -euo pipefail

SOURCE=${UBUNTU_SOURCE:-/etc/apt/sources.list.d/ubuntu.sources}
MIRRORS=${UBUNTU_MIRRORS:-/etc/apt/apt-mirrors.txt}
OS_RELEASE=${UBUNTU_OS_RELEASE:-/etc/os-release}
KEYRING=${UBUNTU_KEYRING:-/usr/share/keyrings/ubuntu-archive-keyring.gpg}

# The policy is read whole and then searched: a search that stops at its first
# match can end apt-cache with SIGPIPE, which pipefail reports as a failure.
candidates() {
  local pkg policy found='Candidate: [^(]'
  for pkg in "$@"; do
    policy=$(apt-cache policy "$pkg") || return 1
    [[ $policy =~ $found ]] || return 1
  done
}

update() {
  sudo apt-get update || echo "::warning::apt-get update failed with status $?:" \
    "going on if apt has a candidate for $*"
}

refuse() {
  echo "::error::the runner (image ${ImageOS:-unknown} version ${ImageVersion:-unknown}) has no" \
    "Ubuntu package source: apt has no candidate for $*" >&2
  exit 1
}

update "$@"
candidates "$@" && exit 0
[ -s "$SOURCE" ] && refuse "$@"

codename=$(. "$OS_RELEASE" && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
if [ -s "$MIRRORS" ]; then
  uris="mirror+file:$MIRRORS"
else
  case $(dpkg --print-architecture) in
    amd64 | i386) uris=http://archive.ubuntu.com/ubuntu/ ;;
    *) uris=http://ports.ubuntu.com/ubuntu-ports/ ;;
  esac
fi

echo "apt has no candidate for $* and $SOURCE is empty or missing:" \
  "writing the Ubuntu source for $codename from $uris again"
sudo tee "$SOURCE" > /dev/null <<EOF
Types: deb
URIs: $uris
Suites: $codename $codename-updates $codename-backports $codename-security
Components: main universe restricted multiverse
Signed-By: $KEYRING
EOF

update "$@"
candidates "$@" || refuse "$@"
