#!/usr/bin/env python3
"""pcap_latency.py: the latency of each h11 exchange on the wire, from a capture of the loopback.

It reads a classic pcap file, with microsecond or nanosecond timestamps in either byte order, of
the link types that a Linux capture writes: Ethernet, which `lo` gives, the two cooked forms that
`any` gives, and raw IP. It reads IPv4 and TCP alone. On a TCP connection that holds one request
at a time, the requests and the responses of h11 alternate, so it matches them in order:

- An exchange starts at the packet that carries the first byte of a request. It ends at the
  packet that carries the last byte of its response.
- The latency from the send is the end less the start.
- From the plan: the i-th request in the order of the sends is planned at the plan's start plus
  i / rate. The first `--skip` requests, which a tool sends before its plan, count in neither.
- From the plan of each connection: the k-th request of a connection is planned at that
  connection's start plus k / (rate / connections), as a tool that plans each connection apart
  does.
- A plan's start is the latest instant that puts no send before its planned instant: the least
  of each send less its offset in the plan. None of the tools compared sends before its plan, so
  this is the tool's own start, or later by the least lateness of all its sends. The first send
  alone would move the plan later by that send's own lateness, and every latency from the plan
  would be that much too low.

A segment that holds no byte past the bytes already seen in its direction is a retransmission, and
it counts once.

    pcap_latency.py <capture.pcap> --port <port> --rate <rate> [--skip <requests>] [--output <file>]

It writes one JSON object, each time in seconds. It needs python3 alone.
"""

import argparse
import json
import mmap
import struct
import sys

NANOSECONDS = 1_000_000_000
# The multiplier that turns a record's fraction of a second into nanoseconds, by the file's magic.
MAGIC_NANOSECONDS = {0xA1B2C3D4: 1_000, 0xA1B23C4D: 1}
GLOBAL_HEADER_LEN = 24
RECORD_HEADER_LEN = 16
LINK_NULL = 0
LINK_ETHERNET = 1
LINK_RAW = 101
LINK_LINUX_SLL = 113
LINK_LINUX_SLL2 = 276
ETHERTYPE_IPV4 = 0x0800
ETHERTYPE_VLAN = 0x8100
ETHERNET_HEADER_LEN = 14
VLAN_TAG_LEN = 4
LINUX_SLL_HEADER_LEN = 16
LINUX_SLL2_HEADER_LEN = 20
NULL_HEADER_LEN = 4
FAMILY_INET = 2
IP_VERSION_4 = 4
IP_PROTOCOL_TCP = 6
IPV4_HEADER = struct.Struct("!BxH5xB2x4s4s")
TCP_HEADER = struct.Struct("!HHIxxxxB")
TCP_HEADER_MIN_LEN = 20
SEQUENCE_MODULUS = 1 << 32
SEQUENCE_HALF = 1 << 31
PERCENTILES = (("p50", 50.0), ("p99", 99.0), ("p99.9", 99.9))


def open_capture(path):
    """Maps the file and reads its global header: the byte order, the time unit and the link."""
    with open(path, "rb") as file:
        data = mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ)
    if len(data) < GLOBAL_HEADER_LEN:
        raise ValueError(f"{path}: no pcap header")
    for order in ("<", ">"):
        magic = struct.unpack_from(order + "I", data, 0)[0]
        if magic in MAGIC_NANOSECONDS:
            link = struct.unpack_from(order + "I", data, 20)[0]
            return data, order, MAGIC_NANOSECONDS[magic], link
    raise ValueError(f"{path}: not a classic pcap file")


def ipv4_offset(link, packet):
    """The offset of the IPv4 header in a packet of this link type, or None for another packet."""
    if link == LINK_ETHERNET:
        offset = ETHERNET_HEADER_LEN
        ethertype = int.from_bytes(packet[offset - 2 : offset], "big")
        if ethertype == ETHERTYPE_VLAN:
            offset += VLAN_TAG_LEN
            ethertype = int.from_bytes(packet[offset - 2 : offset], "big")
        return offset if ethertype == ETHERTYPE_IPV4 else None
    if link == LINK_LINUX_SLL:
        protocol = int.from_bytes(packet[14:16], "big")
        return LINUX_SLL_HEADER_LEN if protocol == ETHERTYPE_IPV4 else None
    if link == LINK_LINUX_SLL2:
        protocol = int.from_bytes(packet[0:2], "big")
        return LINUX_SLL2_HEADER_LEN if protocol == ETHERTYPE_IPV4 else None
    if link == LINK_NULL:
        family = int.from_bytes(packet[0:4], sys.byteorder)
        return NULL_HEADER_LEN if family == FAMILY_INET else None
    if link == LINK_RAW:
        return 0
    raise ValueError(f"link type {link} is not read")


def records(path):
    """Yields the time in nanoseconds and the captured bytes of each record of the file."""
    data, order, fraction_ns, link = open_capture(path)
    header = struct.Struct(order + "IIII")
    offset = GLOBAL_HEADER_LEN
    end = len(data)
    while offset + RECORD_HEADER_LEN <= end:
        seconds, fraction, captured_len, _ = header.unpack_from(data, offset)
        offset += RECORD_HEADER_LEN
        if offset + captured_len > end:
            break
        yield seconds * NANOSECONDS + fraction * fraction_ns, link, data[offset : offset + captured_len]
        offset += captured_len


def tcp_segment(link, packet):
    """The ports, the sequence number and the payload length of a TCP segment, or None."""
    offset = ipv4_offset(link, packet)
    if offset is None or len(packet) < offset + IPV4_HEADER.size:
        return None
    version_length, total_len, protocol, _, _ = IPV4_HEADER.unpack_from(packet, offset)
    if version_length >> 4 != IP_VERSION_4 or protocol != IP_PROTOCOL_TCP:
        return None
    ip_header_len = (version_length & 0x0F) * 4
    tcp_offset = offset + ip_header_len
    if len(packet) < tcp_offset + TCP_HEADER.size:
        return None
    source_port, destination_port, sequence, data_offset = TCP_HEADER.unpack_from(packet, tcp_offset)
    tcp_header_len = (data_offset >> 4) * 4
    if tcp_header_len < TCP_HEADER_MIN_LEN:
        return None
    return source_port, destination_port, sequence, total_len - ip_header_len - tcp_header_len


class Connection:
    """One TCP connection to the server: the next byte of each direction and the open exchange."""

    __slots__ = ("index", "client_next", "server_next", "start", "end", "request_bytes", "response_bytes")

    def __init__(self, index):
        self.index = index
        self.client_next = None
        self.server_next = None
        self.start = None
        self.end = None
        self.request_bytes = 0
        self.response_bytes = 0


def advances(next_sequence, sequence, payload_len):
    """The new next sequence number when the segment carries a byte past `next_sequence`."""
    end = (sequence + payload_len) % SEQUENCE_MODULUS
    if next_sequence is None:
        return end
    ahead = (end - next_sequence) % SEQUENCE_MODULUS
    return end if 0 < ahead < SEQUENCE_HALF else None


class Matcher:
    """Matches the requests and the responses of each connection in order."""

    def __init__(self, port):
        self.port = port
        self.connections = {}
        self.exchanges = []
        self.counts = {"segments": 0, "retransmissions": 0, "strayResponses": 0}

    def connection(self, client_port):
        if client_port not in self.connections:
            self.connections[client_port] = Connection(len(self.connections))
        return self.connections[client_port]

    def close(self, connection):
        """Ends the open exchange of a connection, answered or not."""
        if connection.start is not None:
            self.exchanges.append(
                (
                    connection.start,
                    connection.end,
                    connection.index,
                    connection.request_bytes,
                    connection.response_bytes,
                )
            )
        connection.start, connection.end = None, None
        connection.request_bytes, connection.response_bytes = 0, 0

    def request(self, connection, time_ns, payload_len):
        if connection.response_bytes > 0:
            self.close(connection)
        if connection.start is None:
            connection.start = time_ns
        connection.request_bytes += payload_len

    def response(self, connection, time_ns, payload_len):
        if connection.start is None:
            self.counts["strayResponses"] += 1
            return
        connection.end = time_ns
        connection.response_bytes += payload_len

    def segment(self, time_ns, source_port, destination_port, sequence, payload_len):
        from_client = destination_port == self.port
        connection = self.connection(source_port if from_client else destination_port)
        self.counts["segments"] += 1
        next_name = "client_next" if from_client else "server_next"
        moved = advances(getattr(connection, next_name), sequence, payload_len)
        if moved is None:
            self.counts["retransmissions"] += 1
            return
        setattr(connection, next_name, moved)
        if from_client:
            self.request(connection, time_ns, payload_len)
        else:
            self.response(connection, time_ns, payload_len)

    def finish(self):
        for connection in self.connections.values():
            self.close(connection)
        self.exchanges.sort(key=lambda exchange: exchange[0])
        return self.exchanges


def read_exchanges(path, port):
    """Every exchange of the capture on `port`, in the order of the sends, and the counts."""
    matcher = Matcher(port)
    packets = 0
    for time_ns, link, packet in records(path):
        packets += 1
        segment = tcp_segment(link, packet)
        if segment is None:
            continue
        source_port, destination_port, sequence, payload_len = segment
        if payload_len <= 0 or port not in (source_port, destination_port):
            continue
        matcher.segment(time_ns, source_port, destination_port, sequence, payload_len)
    exchanges = matcher.finish()
    counts = dict(matcher.counts, packets=packets, connections=len(matcher.connections))
    return exchanges, counts


def percentiles(values_ns):
    """The nearest-rank percentiles and the extremes of a list of nanoseconds, in seconds."""
    if not values_ns:
        return None
    ordered = sorted(values_ns)
    result = {}
    for name, percent in PERCENTILES:
        rank = max(1, -(-len(ordered) * percent // 100))
        result[name] = ordered[int(rank) - 1] / NANOSECONDS
    result["max"] = ordered[-1] / NANOSECONDS
    result["min"] = ordered[0] / NANOSECONDS
    return result


def size_check(exchanges, field):
    """The most common byte count of a request or a response, and how many exchanges differ."""
    tally = {}
    for exchange in exchanges:
        tally[exchange[field]] = tally.get(exchange[field], 0) + 1
    if not tally:
        return {"mode": None, "other": 0}
    mode = max(tally, key=tally.get)
    return {"mode": mode, "other": len(exchanges) - tally[mode]}


def plan_latencies(exchanges, period_ns, rate, lateness, latency):
    """Adds the lateness of each send and the latency of each answer, from one plan whose
    request i is due at the plan's start plus i * period_ns / rate. Returns the plan's start."""
    offsets = [index * period_ns // rate for index in range(len(exchanges))]
    start_ns = min(exchange[0] - offset for exchange, offset in zip(exchanges, offsets, strict=True))
    for (start, end, _, _, _), offset in zip(exchanges, offsets, strict=True):
        lateness.append(start - start_ns - offset)
        if end is not None:
            latency.append(end - start_ns - offset)
    return start_ns


def connection_plan_latencies(planned, rate, lateness, latency):
    """The same from one plan for each connection, at the rate divided by the connections."""
    by_connection = {}
    for exchange in planned:
        by_connection.setdefault(exchange[2], []).append(exchange)
    period_ns = len(by_connection) * NANOSECONDS
    for exchanges in by_connection.values():
        plan_latencies(exchanges, period_ns, rate, lateness, latency)


def summarize(exchanges, counts, rate, skip):
    """The wire's counts and percentiles, from the send and from both plans."""
    planned = exchanges[skip:]
    answered = [exchange for exchange in planned if exchange[1] is not None]
    summary = dict(counts, exchanges=len(exchanges), skipped=min(skip, len(exchanges)), rate=rate)
    summary["requests"] = len(planned)
    summary["answered"] = len(answered)
    summary["requestBytes"] = size_check(planned, 3)
    summary["responseBytes"] = size_check(answered, 4)
    if not planned:
        return summary
    summary["firstSend"] = planned[0][0] / NANOSECONDS
    summary["lastResponse"] = max((exchange[1] for exchange in answered), default=0) / NANOSECONDS
    summary["fromSend"] = percentiles([end - start for start, end, _, _, _ in answered])
    lateness, latency = [], []
    start_ns = plan_latencies(planned, NANOSECONDS, rate, lateness, latency)
    summary["planStartAfterFirstSend"] = (start_ns - planned[0][0]) / NANOSECONDS
    summary["fromPlan"] = percentiles(latency)
    summary["lateness"] = percentiles(lateness)
    lateness, latency = [], []
    connection_plan_latencies(planned, rate, lateness, latency)
    summary["fromConnectionPlan"] = percentiles(latency)
    summary["connectionLateness"] = percentiles(lateness)
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("capture")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--rate", type=int, required=True)
    parser.add_argument("--skip", type=int, default=0)
    parser.add_argument("--output")
    arguments = parser.parse_args()
    exchanges, counts = read_exchanges(arguments.capture, arguments.port)
    summary = summarize(exchanges, counts, arguments.rate, arguments.skip)
    text = json.dumps(summary, indent=1)
    if arguments.output:
        with open(arguments.output, "w") as file:
            file.write(text + "\n")
    else:
        print(text)


if __name__ == "__main__":
    main()
