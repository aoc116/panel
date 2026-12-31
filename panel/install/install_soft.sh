#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=1f8b29f538afb8bef7266f67a066949391f1ce67633d168a13d21fd4557f6db3 ;;
    apache) sha=1212e6019f95b30080c7d3fde3716d3bd1d60972fecd956e2a8c29ad3d0041d7 ;;
    httpd) sha=3cbcfccfabdb91bfb44c46cc373b8ff8f79d084d68773e9e05ee30f10a3e7592 ;;
    mysql) sha=ad42c65c59117f3b18bfc256fba043c0e8748226961085b6809d7fe1848ee23d ;;
    mariadb) sha=0efe4759af0d3b0e99dc74b56351322fc43c5b4667e08c07a4bcaafaf4792341 ;;
    gd) sha=46fc4c20fc07371e8a7ca52e6f2141493f8aec8749583d9b87cb05f49843c0b9 ;;
    php) sha=c7827d03836428c911e2d8dd35c4f9939e2136bb8caeda4ef67d0b054e2cdef8 ;;
    pureftpd) sha=1a01ba592dd22839e832a69e7cf6b223d14358cee0352646e9ed005de74d35d4 ;;
    pure-ftpd) sha=6c605cf0b8f71588f73055ec1a820a4664415116638791f6c6ecb8794f6e2318 ;;
    phpmyadmin) sha=f54924de7c1390e8525d42568656c00df024cf6bcc45faa58e6350ba3585d80b ;;
    redis) sha=3340ababf1d534d89d01e02d3a564b85af4a33bed31097a4cb885a1196029168 ;;
    memcached) sha=421926a9135438b052899f055362e6d10b8e81c5f91f633f74d93a224639a305 ;;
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
