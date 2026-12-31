#!/bin/bash
PATH=/bin:/sbin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin:~/bin
export PATH
set -e
install_tmp=/tmp/bt_install.pl
download_Url=${PANEL_MIRROR:-https://raw.githubusercontent.com/aoc116/panel/main}
fetch_asset() (
    set -e
    dest=$1
    rel=$2
    tmp=$(mktemp "$dest.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    if [ -n "${PANEL_ASSETS:-}" ] && [ -f "$PANEL_ASSETS/$rel" ]; then
        cp "$PANEL_ASSETS/$rel" "$tmp"
    else
        [ "${PANEL_OFFLINE:-0}" != 1 ] || exit 1
        curl -fsS --proto '=https' --connect-timeout 10 --max-time 90 -o "$tmp" "${download_Url%/}/$rel"
    fi
    test -s "$tmp"
    chmod 644 "$tmp"
    mv -f "$tmp" "$dest"
)
Install_webssh()
{
	mkdir -p /www/server/panel/plugin/webssh
	echo '正在安装脚本文件...' > $install_tmp
	fetch_asset /www/server/panel/plugin/webssh/index.html install/plugin/webssh/index.html
	fetch_asset /www/server/panel/plugin/webssh/info.json install/plugin/webssh/info.json
	fetch_asset /www/server/panel/plugin/webssh/icon.png install/plugin/webssh/icon.png
	echo '安装完成' > $install_tmp
}

Uninstall_webssh()
{
	rm -rf /www/server/panel/plugin/webssh
}


action=$1
if [ "${1}" == 'install' ];then
	Install_webssh
elif [ "$1" = uninstall ]; then
	Uninstall_webssh
fi
