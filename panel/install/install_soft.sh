#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=d4e2a3ed61e8346368c697f9ae1787cef85d4a8524c553e1d3bdba03b34d5699 ;;
    apache) sha=1f294d6315785abe04327a7fbe7f89aa1d4500911fde34cc3cc281a22d1190c0 ;;
    httpd) sha=50dd2c98dd03247e54e4df69bbe68ff6f1fdc6a57793ba53d342135142f988d6 ;;
    mysql) sha=afa60757d8e46e87fc5b89067f1eb7f63e32af559523d669667213cda26eb9a2 ;;
    mariadb) sha=814b3992f82f31be534355ab94a999a25debfd3b33e787bdca2c6e958b29a54e ;;
    mbstring) sha=f2aa8a9a848dd62ba8f08b109748726e381973199478af525862ce793606388c ;;
    gd) sha=e5e7a6c37e5eba556acdab51cc2f97d9d90f8243a4f5cdb62eb31caebd9a4592 ;;
    php) sha=f001dde8d46f74208a2aaa65285f15ce1d6c8bd4854496d9a88a34819f8f9e6c ;;
    pureftpd) sha=252cf965f2d236bff72a663c76c9f9056b43ae3dae4a40366bdc972827691dc9 ;;
    pure-ftpd) sha=1ab3ef048a8d4927e32b5785617f6bfe498dfe61baf48fb5cafb3193b8c900ca ;;
    phpmyadmin) sha=4915c0b1368fe58a432c053ebeda735b0d3d5bde72b6eef0af6c21d632a61bce ;;
    redis) sha=8d8371e85a74aae1d263802055e3a0ec16de95326121782c7aed6e835ee69e6b ;;
    golang) sha=49f60f5db8990494d02cf4d18cd10e64e644e1dcd8d5d21663c35d103ba937d9 ;;
    nodejs) sha=e1c9f6e9e0ec278a180bfe2e0066dc302d5aeb947bdad2b9370b91a8e4b39e79 ;;
    supervisor) sha=d42aaaf9124af494453cc39e23e99c3ff8e83f9fbbb87f115f400fdf074fa738 ;;
    pgsql_manager) sha=55dde882f9985adf77f6a058cf6c6e677c28831c0fa57d7724ac83a59254a6aa ;;
    total) sha=232d27dc7b848e0906cb2a58f6729a7edd654fa76a6048b509087070ad935c89 ;;
    memcached) sha=24f144973a18517a955be71405fb77dd7d88e3e7b361fe2a3e1e53eaf5044b38 ;;
    *) echo "Unsupported runtime: $name" >&2; exit 2 ;;
esac
if [[ $2 != uninstall && ( $1 == 1 || $1 == 4 ) ]]; then
    echo "极速模式：优先尝试预编译二进制包，未命中时自动回退源码编译。"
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
