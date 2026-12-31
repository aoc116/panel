#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=094c21cd5f3fdb9e31d43734cd6302259d6ef82a6e049598123c84c01c1f97ac ;;
    apache) sha=1f294d6315785abe04327a7fbe7f89aa1d4500911fde34cc3cc281a22d1190c0 ;;
    httpd) sha=50dd2c98dd03247e54e4df69bbe68ff6f1fdc6a57793ba53d342135142f988d6 ;;
    mysql) sha=afa60757d8e46e87fc5b89067f1eb7f63e32af559523d669667213cda26eb9a2 ;;
    mariadb) sha=814b3992f82f31be534355ab94a999a25debfd3b33e787bdca2c6e958b29a54e ;;
    mbstring) sha=f2aa8a9a848dd62ba8f08b109748726e381973199478af525862ce793606388c ;;
    gd) sha=e5e7a6c37e5eba556acdab51cc2f97d9d90f8243a4f5cdb62eb31caebd9a4592 ;;
    php) sha=0091bd490e0d5782ad00f85edaa924eeb1a2a17b963102693b062abbe3503f6c ;;
    pureftpd) sha=252cf965f2d236bff72a663c76c9f9056b43ae3dae4a40366bdc972827691dc9 ;;
    pure-ftpd) sha=1ab3ef048a8d4927e32b5785617f6bfe498dfe61baf48fb5cafb3193b8c900ca ;;
    phpmyadmin) sha=4915c0b1368fe58a432c053ebeda735b0d3d5bde72b6eef0af6c21d632a61bce ;;
    redis) sha=8d8371e85a74aae1d263802055e3a0ec16de95326121782c7aed6e835ee69e6b ;;
    memcached) sha=24f144973a18517a955be71405fb77dd7d88e3e7b361fe2a3e1e53eaf5044b38 ;;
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
