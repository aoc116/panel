#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=nginx svc=nginx prefix=$S/nginx
prepare "$@"
./configure --prefix="$prefix" --sbin-path="$prefix/sbin/nginx" --conf-path="$prefix/conf/nginx.conf" \
    --pid-path="$prefix/logs/nginx.pid" --with-http_ssl_module --with-http_v2_module \
    --with-http_realip_module --with-http_gzip_static_module --with-http_stub_status_module \
    --with-http_sub_module --with-stream --with-stream_ssl_module --with-cc-opt=-Wno-error
compile
cat > "$stage/conf/nginx.conf" <<'CONF'
user www www;
worker_processes auto;
pid /www/server/nginx/logs/nginx.pid;
events { worker_connections 4096; }
http {
    include mime.types;
    default_type application/octet-stream;
    sendfile on;
    keepalive_timeout 60;
    gzip on;
    gzip_min_length 1k;
    gzip_comp_level 2;
    client_max_body_size 50m;
    server_names_hash_bucket_size 512;
    client_header_buffer_size 32k;
    include proxy.conf;
    server {
        listen 0.0.0.0:80 default_server;
        server_name _;
        root /www/server/nginx/html;
        index index.html;
    }
    include /www/server/panel/vhost/nginx/*.conf;
}
CONF
# PHP may already have created conf/ without nginx.conf or fastcgi.conf.
# Overlay the old tree on the staged defaults, never replace the whole tree.
conf=$stage/conf
if [[ -d $prefix/conf ]]; then cp -a "$prefix/conf/." "$conf/"; fi
if [[ ! -s $conf/proxy.conf ]]; then
    cat > "$conf/proxy.conf" <<'PROXY'
client_body_buffer_size 512k;
proxy_connect_timeout 60s;
proxy_read_timeout 60s;
proxy_send_timeout 60s;
proxy_buffer_size 16k;
proxy_buffers 8 16k;
proxy_busy_buffers_size 32k;
PROXY
fi
nginx_pathinfo "$conf"
for php in "$S"/php/[0-9][0-9]; do
    if [[ -f $php/bin/php ]]; then nginx_php_files "$conf" "${php##*/}"; fi
done
# Upgrade the previous installer template without resetting tuned values.
"$PY" - "$conf/nginx.conf" <<'PYNG'
import re, sys
from pathlib import Path
path = Path(sys.argv[1])
body = path.read_text()
active = re.sub(r'#[^\n]*', '', body)
if 'include /www/server/panel/vhost/nginx/*.conf;' in active:
    defaults = [('keepalive_timeout','60'), ('gzip','on'), ('gzip_min_length','1k'),
                ('gzip_comp_level','2'), ('server_names_hash_bucket_size','512'),
                ('client_header_buffer_size','32k'), ('client_max_body_size','50m')]
    add = ['    %s %s;' % (k,v) for k,v in defaults
           if not re.search(r'(?:^|[;{}])\s*'+k+r'\s+', active)]
    if not re.search(r'\binclude\s+(?:[^;]*/)?proxy\.conf\s*;|\bclient_body_buffer_size\s',active):
        add.append('    include proxy.conf;')
    if add:
        body = re.sub(r'(?m)^[ \t]*http\s*\{', lambda m: m[0]+'\n'+'\n'.join(add),body,count=1)
        path.write_text(body)
PYNG
status=$P/vhost/nginx/phpfpm_status.conf
mkdir -p "${status%/*}"
if [[ ! -s $status ]]; then
    cat > "$status" <<'STATUS'
server {
    listen 80;
    server_name 127.0.0.1;
    allow 127.0.0.1;
    deny all;
    location = /nginx_status {
        stub_status;
        access_log off;
    }
    location / { return 404; }
}
STATUS
elif grep -q 'stub_status' "$status" && grep -q 'allow 127.0.0.1;' "$status" && ! grep -q 'deny all;' "$status"; then
    # Restrict the old panel-generated location, not other custom locations.
    sed -i '/^[[:space:]]*location \/nginx_status {/a\        allow 127.0.0.1;\n        deny all;' "$status"
fi
publish html
"$prefix/sbin/nginx" -t
service_file "$prefix/logs/nginx.pid" "$prefix/sbin/nginx" HUP -c "$prefix/conf/nginx.conf"
finish
