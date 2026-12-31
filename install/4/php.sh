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
fetch install/common/php.sh "$PANEL_WORK/php.sh" 2abe1849a8cb03dd5bc4e027c6a7993aa2368546a9c8b1141c2c5a834d78bd69
if [[ $1 != uninstall ]]; then
    py=/www/server/panel/pyenv/bin/python
    [[ -x $py ]] || py=python3
    "$py" -m py_compile "$PANEL_WORK/runtime_fetch.py"
    "$py" "$PANEL_WORK/runtime_fetch.py" --resolve -- php "$2"
    bash "$PANEL_WORK/lib.sh" php "$2"
fi
bash "$PANEL_WORK/php.sh" "$@"
