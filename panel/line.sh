#!/bin/bash

rm -f /www/server/panel/data/home_host.pl

#开启面板的离线面板功能防止大量报错

echo 'True' >/www/server/panel/data/not_network.pl

cp -rf /www/server/panel/config/hosts.json /www/server/panel/config/hosts.json.bk

echo '[ "127.0.0.1" ]' >/www/server/panel/config/hosts.json
