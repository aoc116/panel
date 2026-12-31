#!/bin/bash
# Legacy entry point delegates to the current root installer.
set -e
export PANEL_MIRROR="${PANEL_MIRROR:-https://raw.githubusercontent.com/aoc116/panel/main}"
if [[ -n ${PANEL_ASSETS:-} && -s $PANEL_ASSETS/install_panel.sh ]]; then
    exec /bin/bash "$PANEL_ASSETS/install_panel.sh" "$@"
fi
[[ ${PANEL_OFFLINE:-0} != 1 ]] || { echo '缺少本地 install_panel.sh' >&2; exit 1; }
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
curl --proto '=https' -fsS --connect-timeout 10 --max-time 90 -o "$tmp" "${PANEL_MIRROR%/}/install_panel.sh"
test -s "$tmp"
bash -n "$tmp"
PANEL_REMOTE_ONLY=1 bash "$tmp" "$@"
