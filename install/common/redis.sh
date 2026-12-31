#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=redis svc=redis prefix=$S/redis
prepare "$@"
make -j"$J" BUILD_TLS=yes MALLOC=libc
make PREFIX="$stage" BUILD_TLS=yes MALLOC=libc install
cat > "$stage/redis.conf" <<EOF
bind 127.0.0.1
port 6379
protected-mode yes
daemonize yes
pidfile $prefix/data/redis.pid
dir $prefix/data
logfile $prefix/data/redis.log
EOF
account redis
publish redis.conf data
install -d -o redis -g redis -m750 "$prefix/data"
service_file "$prefix/data/redis.pid" "$prefix/bin/redis-server" restart "$prefix/redis.conf"
finish
