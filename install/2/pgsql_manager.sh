#!/usr/bin/env bash
set -Eeuo pipefail
export PANEL_WORK
PANEL_WORK=$(mktemp -d /var/tmp/panel-runtime.XXXXXXXX)
trap 'rm -rf -- "$PANEL_WORK"' EXIT
fetch() {
    local path=$1 out=$2 checksum=$3
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        cp -- "$PANEL_ASSETS/$path" "$out"
    else
        local base=${PANEL_MIRROR:-https://raw.githubusercontent.com/aoc116/panel/main}
        [[ $base == https://* ]] || exit 2
        curl --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 120 -fsSL --retry 2 "${base%/}/$path" -o "$out"
    fi
    [[ -s $out ]] || { echo "Empty $path" >&2; exit 1; }
    printf '%s  %s\n' "$checksum" "$out" | sha256sum -c -
    if [[ $path == *.sh ]]; then bash -n "$out"; fi
}
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ && $2 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
mkdir -p /www/server
exec 9>/www/server/.runtime.lock
flock -w 180 9 || { echo "Another runtime task is busy" >&2; exit 1; }
fetch install/common/lib.sh "$PANEL_WORK/lib.sh" 17b31887699c0d586bfbf6fd967fbcf3688b3d2a30a0ea09b123eccfda515541
fetch install/common/pgsql_manager.sh "$PANEL_WORK/pgsql_manager.sh" 25a0a9bca9692957ccfc5926ce3279d505789751a5925c8b6b9b122e4de24860
bash "$PANEL_WORK/pgsql_manager.sh" "$@"
