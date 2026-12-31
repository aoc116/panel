#coding:utf-8
import psutil


def main():
    # Inspect local TCP listeners without spawning a thread per port.
    ports = []
    for conn in psutil.net_connections(kind='tcp'):
        if conn.status != psutil.CONN_LISTEN or not conn.laddr:
            continue
        try:
            process = psutil.Process(conn.pid).name() if conn.pid else ''
        except psutil.Error:
            process = ''
        ports.append({'port': conn.laddr.port, 'process': process})
    print(sorted(ports, key=lambda item: item['port']))


if __name__ == '__main__':
    main()
