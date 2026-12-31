#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=memcached svc=memcached prefix=$S/memcached
prepare "$@"
./configure --prefix="$prefix"
compile
account memcached
publish
install -d -o memcached -g memcached -m750 "$prefix/run"
service_file "$prefix/run/memcached.pid" "$prefix/bin/memcached" restart -d -u memcached -U 0 -P "$prefix/run/memcached.pid"
finish
