#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=redis svc=redis prefix=$S/redis
prepare "$@"
# Redis 8 can dispatch optional module builds from both top-level targets.
make -C src -j"$J" BUILD_TLS=yes MALLOC=libc BUILD_WITH_MODULES=no SKIP_VEC_SETS=yes
make -C src PREFIX="$stage" BUILD_TLS=yes MALLOC=libc BUILD_WITH_MODULES=no SKIP_VEC_SETS=yes install
[[ -x $stage/bin/redis-server && -x $stage/bin/redis-cli ]] || die "Incomplete Redis installation"
cat > "$stage/redis.conf" <<EOF
bind 127.0.0.1
port 6379
timeout 0
maxclients 10000
databases 16
maxmemory 0
protected-mode yes
daemonize yes
pidfile $prefix/data/redis.pid
dir $prefix/data
logfile $prefix/data/redis.log
EOF
account redis
# service_file runs redis-server as redis. Preserve existing configuration and data.
chown root:redis "$stage/redis.conf"
chmod 640 "$stage/redis.conf"
chmod 755 "$stage" "$stage/bin"
publish redis.conf data
install -d -o redis -g redis -m750 "$prefix/data"
service_file "$prefix/data/redis.pid" "$prefix/bin/redis-server" restart "$prefix/redis.conf"
finish
