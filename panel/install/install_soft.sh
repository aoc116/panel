#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=b2c75c187f58c32afc3f6512ff8ccae5971f8fd3ad7a992f507a9e763cc093c3 ;;
    apache) sha=19691e7c1b5be3031d3a86a8ac49133e9928ac43a9e38f5c5648b59847101e7e ;;
    httpd) sha=db8be1883bee3b8a61589c1305439517d50bf203cf621c2f4f8a0dd898fe639e ;;
    mysql) sha=4f821d4fab05f5542c1fa6a23c683e3089e6a13bddf756bce682ca1bd21c9074 ;;
    mariadb) sha=a5701d36de726637f1c3bf7a325583854d91ce3f6ead3acba55fc0f639c99335 ;;
    php) sha=5c4dfe11d5a37b861867f019ba2884a2aa27a8b203a1a49080b7d476f1bc4575 ;;
    pureftpd) sha=c7f0f5452ed1d87f465e7c1d0790eb261403d799aad10de6eb3fe65c02de8e7b ;;
    pure-ftpd) sha=c32f7ec4f0f669c2dad14f47ec036f2e21b5297ba5f3b183f794200b9d1e295a ;;
    phpmyadmin) sha=33d8123b40c7e54b79e00ba56f8dae54784da2f1fcacdebddbdbe1e267bbfe59 ;;
    redis) sha=8dbf0bc9988e372b4c51a9b96e0530c4bbb7039afbed6d436f1506369e966d6b ;;
    memcached) sha=f4b504952d43e27dba968c91befc9009afc43cb0bc52f28f2c20c354fe5b81ef ;;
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
