#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=nginx svc=nginx prefix=$S/nginx
prepare "$@"
./configure --prefix="$prefix" --sbin-path="$prefix/sbin/nginx" --conf-path="$prefix/conf/nginx.conf" \
    --pid-path="$prefix/logs/nginx.pid" --with-http_ssl_module --with-http_v2_module \
    --with-http_realip_module --with-http_gzip_static_module --with-cc-opt=-Wno-error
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
    client_max_body_size 50m;
    server {
        listen 0.0.0.0:80 default_server;
        server_name _;
        root /www/server/nginx/html;
        index index.html;
    }
    include /www/server/panel/vhost/nginx/*.conf;
}
CONF
publish conf html
"$prefix/sbin/nginx" -t
service_file "$prefix/logs/nginx.pid" "$prefix/sbin/nginx" HUP -c "$prefix/conf/nginx.conf"
finish
