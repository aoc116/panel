#!/usr/bin/env bash
set -Eeuo pipefail
[[ $# == 4 && $1 =~ ^[0-4]$ && $2 =~ ^(install|update|uninstall)$ ]] || exit 2
name=${3,,}
[[ $4 =~ ^(mariadb_|-Tengine)?[0-9]{1,4}(\.[0-9]{1,5}){0,3}$ ]] || exit 2
case "$name" in
    nginx) sha=b4298f272f32cf3e9648023b3bcac637f1d7735641702483bc8b46be9d3ae0ec ;;
    apache) sha=768a6383810c5d91fe5465204c622cef44ef16180468191209dbe48176e3ec42 ;;
    httpd) sha=df06039d6cb06624216ea1ab80df08cabef8cc3cc851a2d320e2aab074ed9a12 ;;
    mysql) sha=fd4274380f2561897a5a07c16261a2b246b20327f85cc4ca3beaaa7ae2b0888d ;;
    mariadb) sha=7eac86aba875279df6ea030a463c78cbac99c73d693071c461a9a069f29590fa ;;
    mbstring) sha=6499b9a24a4d00267dd7fc71993f89a43a8b00704078f9166cdc16ef82b7c5d4 ;;
    gd) sha=ffb97ff62b3f13fe26981c98966ce3eb12788f0b20d7c1adb9bd92353fa96e4b ;;
    php) sha=96cb1887476ccfa2f52f276b296491b16a91472350ab62f9b7d8dea46cb98daa ;;
    pureftpd) sha=3e7e0201f346a27035337a406c5ed2ec5f72c6223d0509bfb35c6f78a0ccf118 ;;
    pure-ftpd) sha=8e590232282ee58f0a6538df6d067946b6504bc538afbd66a4d67ada6746c28d ;;
    phpmyadmin) sha=e2a19666799f3a2241ae5608da0e579c1e31f944e43db6fbef796c48fb2f92b2 ;;
    redis) sha=b712360f22652cc2e5a74054357af2f739a71d793f3c32d2e5da7c87dcf5328e ;;
    memcached) sha=0cdba3b52f421dae58111e58c53c76d4f4fb0a238fd86fff95d097348f213040 ;;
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
