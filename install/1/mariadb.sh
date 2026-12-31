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
fetch install/common/lib.sh "$PANEL_WORK/lib.sh" ac24afd21870238783a2499ad18036eca47d9945d09087cb36468a8cac5f038e
fetch install/common/runtime_fetch.py "$PANEL_WORK/runtime_fetch.py" 3d29d668b2615cd0171071ab0dce307114daac544a54c914594158ac20fd3d3e
fetch install/common/mysql.sh "$PANEL_WORK/mysql.sh" 6e53145014c5e4c60df331662eeb7d506d0e2f86a48b3231a8baf3b6494439b0
fetch install/common/mariadb.sh "$PANEL_WORK/mariadb.sh" 254a993a149e58f393c940ba765f9efde7f8b54980693c7460c0f912e8487c37
if [[ $1 != uninstall ]]; then
    py=/www/server/panel/pyenv/bin/python
    [[ -x $py ]] || py=python3
    "$py" -m py_compile "$PANEL_WORK/runtime_fetch.py"
    "$py" "$PANEL_WORK/runtime_fetch.py" --resolve -- mariadb "$2"
    bash "$PANEL_WORK/lib.sh" mariadb "$2"
fi
bash "$PANEL_WORK/mariadb.sh" "$@"
