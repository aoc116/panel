#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=30da651117a67a13129a9d913beb6b531e38e4deeccbd4f5e29afd921b9d289a ;;
    apache) sha=c08f9deec2c32914923cc9670865f87b3449898282fcd7571988757e8aa5395a ;;
    httpd) sha=d6ce94c0299a548985e69cd8cc00f15e3a75524fe2fb9fbe9d2b41c992916545 ;;
    mysql) sha=27c2580305846f44c57598b4be17d4227f45ae4aaada665a8241d0eed22a277a ;;
    mariadb) sha=283a9c0668c71d665c0382a7f3aaee2645799157b9cc095171bc7c4fd2fbbc41 ;;
    php) sha=5375f0bcd0a380c6e11c39933615dc108bbbc2ec2079a4b93ccd9bbbec7b5b4f ;;
    pureftpd) sha=3fa8b11654fa1a4b7c4dd805a4ba1806f3f2a00b65462daf13a34764e6963270 ;;
    pure-ftpd) sha=0099ff2895e81b3ff85647044818a1acf8d689e6fa5b7a1e74cb39a89c99bf27 ;;
    phpmyadmin) sha=a4a86091ae3bdaa3d7857380139440646997cfd447f1f0109bc71f784a3297cf ;;
    redis) sha=97fb6c1351beffb30e9bfb8c9468eb55038c07142bc1eed1dd10f4858158cef0 ;;
    memcached) sha=7552c3d9f609852c1641d53d5ebaabbcdc2365767f7aab1f68a00a5b19af3971 ;;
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
