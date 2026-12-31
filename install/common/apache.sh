#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=apache svc=httpd prefix=$S/apache
prepare "$@"
args=(--prefix="$prefix" --enable-so --enable-status --enable-info --enable-ssl --enable-rewrite --enable-headers --enable-deflate --enable-proxy --enable-proxy-http --with-apr="$(command -v apr-1-config)" --with-apr-util="$(command -v apu-1-config)")
if [[ $full == 2.4.* ]]; then args+=(--enable-proxy-fcgi --enable-mpms-shared=all --with-mpm=event); else args+=(--enable-actions --enable-cgi); fi
./configure "${args[@]}"
compile
conf=$stage/conf/httpd.conf
sed -Ei 's/^User .*/User www/;s/^Group .*/Group www/;s/^#(LoadModule (rewrite|proxy|proxy_fcgi|ssl|socache_shmcb|headers)_module )/\1/' "$conf"
echo 'ServerName localhost' >> "$conf"
echo "Include $prefix/conf/extra/httpd-vhosts.conf" >> "$conf"
mkdir -p "$stage/conf/extra"
echo "Include $P/vhost/apache/*.conf" > "$stage/conf/extra/httpd-vhosts.conf"
touch "$P/vhost/apache/000-panel.conf"
# Preserve site settings on update, but keep new modules and fill missing includes.
extra=$stage/conf/extra
if [[ -d $prefix/conf ]]; then cp -a "$prefix/conf/." "$stage/conf/"; fi
sed -Ei 's/^[[:space:]]*#[[:space:]]*(LoadModule (status|info)_module )/\1/' "$conf"
for module in status info; do
    if [[ -f $stage/modules/mod_$module.so ]] && ! grep -Eq "^[[:space:]]*LoadModule[[:space:]]+${module}_module[[:space:]]" "$conf"; then
        echo "LoadModule ${module}_module modules/mod_$module.so" >> "$conf"
    fi
done
for item in default mpm info; do
    file=httpd-$item.conf
    if ! grep -Eq "^[[:space:]]*Include(Optional)?[[:space:]]+.*extra/$file" "$conf"; then
        echo "Include conf/extra/$file" >> "$conf"
    fi
    sed -i "\|^#Include conf/extra/$file$|d" "$conf"
done
if [[ ! -s $prefix/conf/extra/httpd-default.conf ]]; then
    cat > "$extra/httpd-default.conf" <<'DEFAULT'
Timeout 60
KeepAlive On
KeepAliveTimeout 5
MaxKeepAliveRequests 100
DEFAULT
fi
mpm=$extra/httpd-mpm.conf
if [[ ! -s $prefix/conf/extra/httpd-mpm.conf ]]; then : > "$mpm"; fi
if ! grep -q '^<IfModule mpm_event_module>' "$mpm"; then
    cat >> "$mpm" <<'MPM'
<IfModule mpm_event_module>
    StartServers 2
    MinSpareThreads 25
    MaxSpareThreads 75
    ThreadsPerChild 25
    MaxRequestWorkers 150
    MaxConnectionsPerChild 0
</IfModule>
MPM
fi
if [[ ! -s $prefix/conf/extra/httpd-info.conf ]] || grep -q 'Require host .example.com' "$extra/httpd-info.conf" || ! grep -Eq '^[[:space:]]*SetHandler[[:space:]]+server-status' "$extra/httpd-info.conf"; then
    if [[ $full == 2.4.* ]]; then
        access='Require ip 127.0.0.1 ::1'
    else
        access=$'Order deny,allow\n    Deny from all\n    Allow from 127.0.0.1 ::1'
    fi
    cat > "$extra/httpd-info.conf" <<EOF
ExtendedStatus On
<Location /server-status>
    SetHandler server-status
    $access
</Location>
<Location /server-info>
    SetHandler server-info
    $access
</Location>
EOF
fi
publish htdocs
"$prefix/bin/httpd" -t
service_file "$prefix/logs/httpd.pid" "$prefix/bin/httpd" USR1 -f "$prefix/conf/httpd.conf"
finish
