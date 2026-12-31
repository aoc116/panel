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
fetch install/common/lib.sh "$PANEL_WORK/lib.sh" 313b14bee3234032056f3573375e9c477f1cc62ca01acda864770b8475325398
bash "$PANEL_WORK/lib.sh" "$@"
