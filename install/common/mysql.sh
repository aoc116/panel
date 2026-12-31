#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=mysql svc=mysqld prefix=$S/mysql
prepare "$@"
data=$S/data
db=$P/data/default.db
[[ -f $db ]] || die "Missing panel database"
fresh=1
if [[ ${PANEL_PREBUILT_STAGE_ONLY:-0} != 1 ]]; then
if [[ -d $data && -n $(ls -A "$data") ]]; then
    fresh=0
    [[ -d $data/mysql && -s $prefix/version_check.pl ]] || die "Unmanaged data directory, refusing to initialize"
    prev=$(cat "$prefix/version_check.pl")
    target=$full
    if [[ $engine == mariadb ]]; then target=mariadb_$full; fi
    [[ ${prev%.*} == "${target%.*}" && $(printf '%s\n' "$prev" "$target" | sort -V | tail -1) == "$target" ]] ||
        die "Cross-branch migration or downgrade requires separate backup and migration"
    grep -Eq '^[[:space:]]*datadir[[:space:]]*=[[:space:]]*/www/server/data/?[[:space:]]*$' /etc/my.cnf || die "Confirm existing datadir before update"
    [[ -s /etc/my.cnf ]] || die "Missing my.cnf on update"
elif [[ $action == update ]]; then
    die "Missing data directory on update"
fi
if ((fresh)) && [[ -e /etc/my.cnf ]] && ! grep -q '^# panel-runtime' /etc/my.cnf; then
    if [[ -d /var/lib/mysql/mysql ]] || grep -Eq '^[[:space:]]*(datadir|socket)[[:space:]]*=' /etc/my.cnf; then
        die "Existing system MySQL configuration detected"
    fi
    cp -a /etc/my.cnf "/etc/my.cnf.before-panel.$(date +%s)"
fi
account mysql
fi
if (( ! prebuilt )); then
cm=cmake
if command -v cmake3 >/dev/null; then cm=cmake3; fi
mkdir build-panel
cd build-panel
flags=(-DCMAKE_INSTALL_PREFIX="$prefix" -DMYSQL_DATADIR="$data" -DMYSQL_UNIX_ADDR=/tmp/mysql.sock
       -DWITH_SSL=system -DWITH_UNIT_TESTS=OFF -DWITHOUT_TESTS=ON -DCMAKE_BUILD_TYPE=Release)
if [[ $engine == mysql && ( $full == 5.7.* || $full == 8.0.* ) ]]; then
    if [[ -d ../boost ]]; then flags+=(-DWITH_BOOST="$d/src/boost")
    elif [[ -n ${PANEL_BOOST:-} ]]; then flags+=(-DWITH_BOOST="$PANEL_BOOST")
    elif [[ -n ${PANEL_ASSETS:-} ]]; then flags+=(-DWITH_BOOST="$PANEL_ASSETS/boost")
    else flags+=(-DDOWNLOAD_BOOST=1 -DWITH_BOOST="$d/boost"); fi
fi
if [[ $engine == mariadb ]]; then flags+=(-DPLUGIN_ROCKSDB=NO -DPLUGIN_COLUMNSTORE=NO -DWITH_EMBEDDED_SERVER=OFF); fi
"$cm" .. "${flags[@]}"
compile
fi
if [[ ! -x $stage/bin/mysql && -x $stage/bin/mariadb ]]; then ln -s mariadb "$stage/bin/mysql"; fi
if [[ ! -x $stage/bin/mysqld && -x $stage/bin/mariadbd ]]; then ln -s mariadbd "$stage/bin/mysqld"; fi
[[ -x $stage/bin/mysqld && -x $stage/bin/mysql ]] || die "Incomplete database build"
stage_done
publish
if ((fresh)); then
    install -d -o mysql -g mysql -m750 "$data"
    cat > /etc/my.cnf <<EOF
# panel-runtime
[client]
port = 3306
socket = /tmp/mysql.sock
[mysqld]
user = mysql
basedir = $prefix
datadir = $data
socket = /tmp/mysql.sock
pid-file = $data/mysql.pid
bind-address = 127.0.0.1
port = 3306
character-set-server = utf8mb4
key_buffer_size = 16M
table_open_cache = 1024
thread_cache_size = 16
max_connections = 151
innodb_buffer_pool_size = 128M
innodb_log_buffer_size = 16M
tmp_table_size = 32M
max_heap_table_size = 32M
sort_buffer_size = 256K
read_buffer_size = 128K
read_rnd_buffer_size = 256K
join_buffer_size = 256K
thread_stack = 1024K
binlog_cache_size = 32K
EOF
    if [[ $engine == mariadb || $full == 5.* ]]; then
        printf 'query_cache_type = 0\nquery_cache_size = 0\n' >> /etc/my.cnf
    fi
    if [[ $engine == mysql && $full != 5.* ]]; then echo 'mysqlx = OFF' >> /etc/my.cnf; fi
    if [[ $engine == mariadb || $full == 5.[156].* ]]; then
        init=$prefix/scripts/mysql_install_db
        for f in "$prefix"/{scripts,bin}/{mariadb-install-db,mysql_install_db}; do
            if [[ -x $f ]]; then init=$f; break; fi
        done
        "$init" --defaults-file=/etc/my.cnf --basedir="$prefix" --user=mysql --datadir="$data"
    else
        "$prefix/bin/mysqld" --defaults-file=/etc/my.cnf --initialize-insecure --user=mysql
    fi
    # No external socket or TCP access until a password has been verified.
    run=$data/.panel-bootstrap
    install -d -o mysql -g mysql -m700 "$run"
    "$prefix/bin/mysqld" --defaults-file=/etc/my.cnf --skip-networking --socket="$run/mysql.sock" --pid-file="$run/pid" &
    child=$!
    trap 'kill -TERM "$child" 2>/dev/null || true; wait "$child" || true' EXIT
    for i in {1..120}; do
        [[ ! -S $run/mysql.sock ]] || break
        kill -0 "$child"; sleep 1
    done
    "$PY" - "$db" "$prefix/bin/mysql" "$run/mysql.sock" "$engine" "$full" "$d" <<'PY'
import secrets, sqlite3, subprocess, sys, os
db, client, sock, engine, version, work = sys.argv[1:]
pwd = 'Bt9!' + secrets.token_hex(20)
args = ['--socket='+sock, '--protocol=socket', '-uroot']
opt = work + '/client.cnf'
with open(opt, 'x') as f:
    os.chmod(opt, 0o600)
    f.write('[client]\npassword='+pwd+'\n')
sql = "ALTER USER 'root'@'localhost' IDENTIFIED BY '%s';" % pwd
if version.startswith(('5.5.', '5.6.', '5.1.', '10.0.', '10.1.')):
    sql = "SET PASSWORD FOR 'root'@'localhost'=PASSWORD('%s');" % pwd
with sqlite3.connect(db, timeout=30) as con:
    if not con.execute('SELECT id FROM config WHERE id=1').fetchone():
        raise RuntimeError('missing panel config')
    subprocess.run([client,'--no-defaults']+args, input=(sql+'\n').encode(), check=True,
                   stderr=subprocess.DEVNULL)
    subprocess.run([client,'--defaults-file='+opt]+args+['-e','SELECT 1'], check=True)
    con.execute('UPDATE config SET mysql_root=? WHERE id=1',(pwd,))
os.unlink(opt)
PY
    kill -TERM "$child"
    wait "$child"
    trap - EXIT
    rmdir "$run"
fi
service_file "$data/mysql.pid" "$prefix/bin/mysqld" HUP --defaults-file=/etc/my.cnf --user=mysql --pid-file="$data/mysql.pid"
finish
