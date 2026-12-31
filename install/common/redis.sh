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
publish redis.conf data
[[ -f $prefix/redis.conf && ! -L $prefix/redis.conf && ! -L $prefix/data ]] || die 'Unsafe Redis configuration or data directory'
chmod 755 "$prefix" "$prefix/bin"
chown root:redis "$prefix/redis.conf"
chmod 640 "$prefix/redis.conf"
install -d -o redis -g redis -m755 "$prefix/data"
for parent in /www "$S"; do
    if ! runuser -u redis -- test -x "$parent"; then
        if command -v setfacl >/dev/null; then
            setfacl -m u:redis:--x "$parent"
        else
            chmod a+x "$parent"
        fi
        runuser -u redis -- test -x "$parent" || die "Redis cannot traverse $parent"
    fi
done
service_file "$prefix/data/redis.pid" "$prefix/bin/redis-server" restart "$prefix/redis.conf"
finish
