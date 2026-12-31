#!/usr/bin/env python
#coding:utf-8
import os, sys, socket, struct, select, time

def checksum(source_string):
    sum = 0
    countTo = (len(source_string)//2)*2
    count = 0
    while count<countTo:
        thisVal = source_string[count + 1]*256 + source_string[count]
        sum = sum + thisVal
        sum = sum & 0xffffffff
        count = count + 2
    if countTo<len(source_string):
        sum = sum + source_string[len(source_string) - 1]
        sum = sum & 0xffffffff
    sum = (sum >> 16) + (sum & 0xffff)
    sum = sum + (sum >> 16)
    answer = ~sum
    answer = answer & 0xffff
    answer = answer >> 8 | (answer << 8 & 0xff00)
    return answer

def receive_one_ping(my_socket, ID, timeout):
    timeLeft = timeout
    while True:
        startedSelect = time.time()
        whatReady = select.select([my_socket], [], [], timeLeft)
        howLongInSelect = (time.time() - startedSelect)
        if whatReady[0] == []: return
        timeReceived = time.time()
        recPacket, addr = my_socket.recvfrom(1024)
        if len(recPacket) < 36:
            return None
        offset = (recPacket[0] & 15) * 4
        if offset < 20 or len(recPacket) < offset + 16:
            return None
        icmpHeader = recPacket[offset:offset + 8]
        type, code, checksum, packetID, sequence = struct.unpack("bbHHh", icmpHeader)
        if type == 0 and code == 0 and packetID == ID:
            bytesInDouble = struct.calcsize("d")
            timeSent = struct.unpack("d", recPacket[offset + 8:offset + 8 + bytesInDouble])[0]
            return timeReceived - timeSent
        timeLeft = timeLeft - howLongInSelect
        if timeLeft <= 0: return

def send_one_ping(my_socket, dest_addr, ID):
    dest_addr = socket.gethostbyname(dest_addr)
    my_checksum = 0
    ICMP_ECHO_REQUEST = 8
    header = struct.pack("bbHHh", ICMP_ECHO_REQUEST, 0, my_checksum, ID, 1) #压包
    bytesInDouble = struct.calcsize("d")
    data = (192 - bytesInDouble) * b"Q"
    data = struct.pack("d", time.time()) + data
    my_checksum = checksum(header + data)
    header = struct.pack("bbHHh", ICMP_ECHO_REQUEST, 0, socket.htons(my_checksum), ID, 1)
    packet = header + data
    my_socket.sendto(packet, (dest_addr, 1)) # Don't know about the 1

def do_one(dest_addr, timeout):
    icmp = socket.getprotobyname("icmp")
    with socket.socket(socket.AF_INET, socket.SOCK_RAW, icmp) as my_socket:
        my_id = os.getpid() & 0xFFFF
        send_one_ping(my_socket, dest_addr, my_id)
        return receive_one_ping(my_socket, my_id, timeout)


def get_ping(dest_addr='127.0.0.1', timeout=0.5):
    if isinstance(dest_addr, (float, int)):
        timeout, dest_addr = dest_addr, '127.0.0.1'
    try:
        delay = do_one(dest_addr, timeout)
    except OSError:
        return -2
    return -1 if delay is None else delay * 1000


class Test:
    # Public route only measures the direct connection peer.
    def check(self, get):
        from flask import request
        import ipaddress
        try:
            peer = ipaddress.IPv4Address(request.remote_addr)
        except (ValueError, TypeError):
            return None
        if getattr(get, 'act', 'get_ping') not in ('get_ping', 'ping'):
            return None
        return {'act': 'get_ping', 'peer': str(peer)}

    def get_ping(self, args):
        return get_ping(args['peer'])


if __name__ == '__main__':
    print(get_ping(sys.argv[1] if len(sys.argv) > 1 else '127.0.0.1', 2))
