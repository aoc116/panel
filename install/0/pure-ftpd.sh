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
fetch install/common/lib.sh "$PANEL_WORK/lib.sh" cd0ca55cf786d2413936ff93c1c2d10a363615f3e1f0cddd3855c70fbf4d0122
fetch install/common/runtime_fetch.py "$PANEL_WORK/runtime_fetch.py" 3d29d668b2615cd0171071ab0dce307114daac544a54c914594158ac20fd3d3e
fetch install/common/pureftpd.sh "$PANEL_WORK/pureftpd.sh" 3a3d4cbe57a2edd43c4e812bda14fad12b58d0bab878a03573cb008eda20babe
fetch install/common/pure-ftpd.sh "$PANEL_WORK/pure-ftpd.sh" 550892a4f1e8ceb60d2d6c1041d2525b83de7211cd7eab0830e5509c92d3d43b
if [[ $1 != uninstall ]]; then
    py=/www/server/panel/pyenv/bin/python
    [[ -x $py ]] || py=python3
    "$py" -m py_compile "$PANEL_WORK/runtime_fetch.py"
    "$py" "$PANEL_WORK/runtime_fetch.py" --resolve -- pure-ftpd "$2"
    bash "$PANEL_WORK/lib.sh" pure-ftpd "$2"
fi
bash "$PANEL_WORK/pure-ftpd.sh" "$@"
