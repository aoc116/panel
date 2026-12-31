#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=apache svc=httpd prefix=$S/apache
prepare "$@"
args=(--prefix="$prefix" --enable-so --enable-ssl --enable-rewrite --enable-headers --enable-deflate --enable-proxy --enable-proxy-http --with-apr="$(command -v apr-1-config)" --with-apr-util="$(command -v apu-1-config)")
if [[ $full == 2.4.* ]]; then args+=(--enable-proxy-fcgi --enable-mpms-shared=all); else args+=(--enable-actions --enable-cgi); fi
./configure "${args[@]}"
compile
conf=$stage/conf/httpd.conf
sed -Ei 's/^User .*/User www/;s/^Group .*/Group www/;s/^#(LoadModule (rewrite|proxy|proxy_fcgi|ssl|socache_shmcb|headers)_module )/\1/' "$conf"
echo 'ServerName localhost' >> "$conf"
echo "Include $prefix/conf/extra/httpd-vhosts.conf" >> "$conf"
mkdir -p "$stage/conf/extra"
echo "Include $P/vhost/apache/*.conf" > "$stage/conf/extra/httpd-vhosts.conf"
touch "$P/vhost/apache/000-panel.conf"
publish conf htdocs
"$prefix/bin/httpd" -t
service_file "$prefix/logs/httpd.pid" "$prefix/bin/httpd" USR1 -f "$prefix/conf/httpd.conf"
finish
