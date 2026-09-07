"""Per-connection domestic DNS and verified existing route; no OS changes."""
import ipaddress
import socket
import ssl
import subprocess
from protocol import ProtocolError

HOST = 'asr.cloud.tencent.com'


def public_addresses(answer):
    addresses = []
    for line in answer.splitlines():
        try:
            address = ipaddress.IPv4Address(line.strip())
        except ipaddress.AddressValueError:
            continue
        if address.is_global and str(address) not in addresses:
            addresses.append(str(address))
    return addresses


def route_is_direct(output, gateway):
    fields = dict(line.strip().split(':', 1) for line in output.splitlines() if ':' in line)
    return (fields.get('gateway', '').strip() == gateway
            and fields.get('interface', '').strip().startswith('en'))


def direct_tls_socket(resolver, gateway):
    # Only the Tencent speech hostname is resolved through this path.
    ipaddress.IPv4Address(resolver)
    ipaddress.IPv4Address(gateway)
    answer = subprocess.run(['/usr/bin/dig', '+time=3', '+tries=1', '+short',
                             '@' + resolver, HOST, 'A'], check=True,
                            capture_output=True, text=True, timeout=5).stdout
    addresses = public_addresses(answer)
    if not addresses:
        raise ProtocolError('国内DNS未返回有效腾讯IPv4地址；不回退VPN')
    selected = None
    for address in addresses:
        route = subprocess.run(['/sbin/route', '-n', 'get', address], check=True,
                               capture_output=True, text=True, timeout=3).stdout
        if route_is_direct(route, gateway):
            selected = address
            break
    if selected is None:
        raise ProtocolError('腾讯目标未命中指定直连网关；不改路由、不回退VPN')
    raw = socket.create_connection((selected, 443), timeout=8)
    try:
        # Still verifies Tencent hostname/certificate and sends the original SNI.
        return ssl.create_default_context().wrap_socket(raw, server_hostname=HOST)
    except Exception:
        raw.close()
        raise
