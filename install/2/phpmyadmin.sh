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
fetch install/common/lib.sh "$PANEL_WORK/lib.sh" 313b14bee3234032056f3573375e9c477f1cc62ca01acda864770b8475325398
fetch install/common/runtime_fetch.py "$PANEL_WORK/runtime_fetch.py" 3d29d668b2615cd0171071ab0dce307114daac544a54c914594158ac20fd3d3e
fetch install/common/phpmyadmin.sh "$PANEL_WORK/phpmyadmin.sh" d6fc639edd0048e5053a4dbeffa738d8e9fb41d75d2063b953d1475d69a52e0b
if [[ $1 != uninstall ]]; then
    py=/www/server/panel/pyenv/bin/python
    [[ -x $py ]] || py=python3
    "$py" -m py_compile "$PANEL_WORK/runtime_fetch.py"
    "$py" "$PANEL_WORK/runtime_fetch.py" --resolve -- phpmyadmin "$2"
    bash "$PANEL_WORK/lib.sh" phpmyadmin "$2"
fi
bash "$PANEL_WORK/phpmyadmin.sh" "$@"
