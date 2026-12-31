#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=1c6fde407db291bb3e480e454e3eefe94b7e18f48847c3671ebfc29f6f0b9387 ;;
    apache) sha=27ccd35e899d00ac43971395671cc3c617b6946709bdd9340d2b0ea36f07745d ;;
    httpd) sha=c7822ea2bdc58ba310706d6ee5d6f987caaaa2ecc76d1cf895af698e6f219b04 ;;
    mysql) sha=d0bef7bac4eb5a0f57e0601c3a3c7e9461e6887ec42dd6b4ed677d252cb487d2 ;;
    mariadb) sha=6a50dcabf27a999dac4eb4cd7eeab43463d7b6aec636bcfafa1bf6ed5cdd6bb0 ;;
    mbstring) sha=7f0d1f68a606216ef9331cacb78bec5a5cdbfb7569233501377e7910378cad19 ;;
    gd) sha=328f3b5be630b2d49c7ef3ccc26ccd430bd699e001b5ddfec6df691d5ab5c87b ;;
    php) sha=c901a907135d1f9043296bd27e00ee2e072ee32d14e0cc750d4d0937b8d59877 ;;
    pureftpd) sha=b74dc848568b1490d2026778322049101116839054f2c613f4bca25cb15aa27b ;;
    pure-ftpd) sha=6a879900a786bc24ecb8589e5c61b9bd127019152eba1460cc4d613830c0c98d ;;
    phpmyadmin) sha=13289ab11a40379d2c5fc9663b257b8425638c6e93dc3709809d693bb600c9d1 ;;
    redis) sha=494a2a5512ec3c2adc99d2ed8054da83c1e85fb84816eac17222d602118f287e ;;
    memcached) sha=d4e06b463bb925ea642906f325c13df6fdd2501cd1f6e2d6aa83b6d462adc45d ;;
    *) echo "Unsupported runtime: $name" >&2; exit 2 ;;
esac
if [[ $1 == 1 || $1 == 4 ]]; then
    echo "极速模式暂无匹配二进制包，自动切换到源码编译或系统包安装。"
fi
work=$(mktemp -d /var/tmp/install-soft.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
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
fetch "install/$1/$name.sh" "$work/install.sh" "$sha"
bash "$work/install.sh" "$2" "$4"
