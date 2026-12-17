#!/usr/bin/env bash
# Non-mutating preview of apt-get dist-upgrade (or upgrade) on a Pi -- apt's
# own -s simulate flag installs/removes nothing. Primary caller is CI, as
# the dry-run step a human reviews before approving apply-updates.sh's real
# dist-upgrade run. Run against any Pi with SSH access, or non-interactively
# from CI: set PI_SSH and SSH_KEY_FILE.
#
# Requires the /etc/sudoers.d/pi-provision NOPASSWD entry that
# install-node-exporter.sh/label-node.sh bootstrap on first run -- run one
# of those against a Pi before this one.
set -euo pipefail

MODE="${MODE:-dist-upgrade}"

if [[ -z "${PI_SSH:-}" ]]; then
  read -rp "Pi SSH target (e.g. pi@nodename.local): " PI_SSH

  if [[ -z "$PI_SSH" ]]; then
    echo "No target given."
    exit 1
  fi
fi

PI_NAME="${PI_NAME:-${PI_SSH#*@}}"
PI_NAME="${PI_NAME%%.*}"

SSH_OPTS=(-o StrictHostKeyChecking=accept-new)
if [[ -n "${SSH_KEY_FILE:-}" ]]; then
  SSH_OPTS+=(-i "$SSH_KEY_FILE")
fi

echo "Simulating $MODE on $PI_SSH..."
# shellcheck disable=SC2029 # intentional: PI_NAME/MODE are meant to expand
# locally here, becoming literal env-var assignments on the remote sudo
# command line.
SIMULATION="$(ssh "${SSH_OPTS[@]}" "$PI_SSH" "sudo PI_NAME='${PI_NAME}' MODE='${MODE}' bash -s" <<'EOF'
set -euo pipefail

apt-get update -qq >&2
apt-get -s "$MODE"
EOF
)"

echo "$SIMULATION"

REMOVALS="$(grep '^Remv' <<<"$SIMULATION" || true)"
if [[ -n "$REMOVALS" ]]; then
  echo "::warning::$MODE on ${PI_NAME} would remove packages, not just install them"
  echo ""
  echo "Packages that would be removed:"
  echo "$REMOVALS"
fi

echo "Done."
