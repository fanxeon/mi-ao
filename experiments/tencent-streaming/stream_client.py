"""Opt-in realtime transport; PCM on stdin, one final JSON on stdout.

Never logs signed URLs/credentials/audio/partial text. No automatic cloud retry.
"""
import argparse
from datetime import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import queue
import secrets
import stat
import sys
import threading
import time
import uuid
from protocol import PCMChunks, ProtocolError, Results, signed_url


def private_json(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd) as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise ProtocolError('本地配置必须属于当前用户且权限为600')
        return json.load(source)


def reserve(voice_id, state):
    """Share V2's 1000-attempt local-day ledger; failures count as attempts."""
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(state / 'attempts.json', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'r+') as ledger:
        fcntl.flock(ledger, fcntl.LOCK_EX)
        raw = ledger.read()
        entries = json.loads(raw) if raw else {}
        attempts = entries.setdefault(datetime.now().strftime('%Y-%m-%d'), [])
        digest = hashlib.sha256(('stream:' + voice_id).encode()).hexdigest()
        if digest in attempts or len(attempts) >= 1000:
            raise ProtocolError('重复请求或达到每天1000次本地调用上限')
        attempts.append(digest)
        ledger.seek(0)
        ledger.truncate()
        json.dump(entries, ledger)
        ledger.flush()
        os.fsync(ledger.fileno())


def connect(auth, app_id, voice_id, state, direct_dns=None, direct_gateway=None):
    import websocket
    if auth.get('token'):
        raise ProtocolError('临时凭据的流式鉴权尚未适配；不自动更换密钥')
    url = signed_url(app_id, auth['secret_id'], auth['secret_key'], voice_id,
                     int(time.time()), secrets.randbelow(2**31))
    transport = None
    if direct_dns:
        from direct_transport import direct_tls_socket
        transport = direct_tls_socket(direct_dns, direct_gateway)
    try:
        reserve(voice_id, state)
        socket = websocket.create_connection(url, timeout=8, redirect_limit=0, socket=transport)
    except Exception:
        if transport is not None:
            transport.close()
        raise
    try:
        reply = json.loads(socket.recv())
        if reply.get('code') != 0:
            code = reply.get('code')
            raise ProtocolError('腾讯流式握手拒绝，错误码=' + str(code) if type(code) is int
                                else '腾讯流式握手结果无效')
        if reply.get('voice_id') != voice_id:
            raise ProtocolError('腾讯流式握手会话不匹配')
        socket.settimeout(1)
        return socket
    except Exception:
        socket.close(timeout=1)
        raise


def recognize(socket, voice_id, source, clock=time.monotonic):
    """Bounded producer/consumer. Network backpressure never drops audio silently."""
    import websocket
    packets = queue.Queue(maxsize=320)  # <= 64 sec; actual duration capped to 60
    done = threading.Event()
    released = threading.Event()
    stop = threading.Event()
    lock = threading.Lock()
    errors = []
    state = Results(voice_id)
    started = clock()
    first_result = []
    release_at = []
    total = [0]

    def fail():
        with lock:
            errors.append(True)
        stop.set()
        done.set()

    def read_audio():
        chunks = PCMChunks()
        try:
            while not stop.is_set():
                data = source.read(6400)
                if not data:
                    tail = chunks.finish()
                    if tail:
                        packets.put(tail, timeout=1)
                    release_at.append(clock())
                    released.set()
                    packets.put(None, timeout=1)
                    return
                for packet in chunks.append(data):
                    packets.put(packet, timeout=1)
        except Exception:
            fail()

    def receive():
        try:
            while not stop.is_set():
                try:
                    raw = socket.recv()
                except websocket.WebSocketTimeoutException:
                    if clock() - started > 80:
                        raise ProtocolError('流式总时限已到')
                    continue
                if not raw:
                    raise ProtocolError('云端提前断开')
                reply = json.loads(raw)
                with lock:
                    state.accept(reply)
                    if reply.get('result') and not first_result:
                        first_result.append(clock())
                    if state.final:
                        done.set()
                        return
        except Exception:
            fail()

    reader = threading.Thread(target=read_audio, daemon=True)
    receiver = threading.Thread(target=receive, daemon=True)
    reader.start()
    receiver.start()
    next_send = clock()
    try:
        while not stop.is_set():
            if clock() - started > 75:
                raise ProtocolError('流式录音总时限已到')
            try:
                packet = packets.get(timeout=1)
            except queue.Empty:
                continue
            if packet is None:
                with lock:
                    state.end_sent()
                socket.send('{"type":"end"}')
                break
            delay = next_send - clock()
            if delay > 0 and stop.wait(delay):
                break
            socket.send_binary(packet)
            total[0] += len(packet)
            next_send = max(next_send, clock()) + len(packet) / 32000
        if not done.wait(12):
            raise ProtocolError('松手后云端收尾超时')
        with lock:
            if errors or not released.is_set():
                raise ProtocolError('流式连接失败；不发送部分文字，不自动重传')
            text = state.take_final()
        return dict(text=text, audio_seconds=round(total[0] / 32000, 3),
                    first_result_seconds=round(first_result[0] - started, 3) if first_result else None,
                    release_to_final_seconds=round(clock() - release_at[0], 3))
    finally:
        stop.set()
        socket.close(timeout=1)
        receiver.join(timeout=2)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument('--account', required=True, type=Path)
    parser.add_argument('--probe', action='store_true')
    parser.add_argument('--direct-dns')
    parser.add_argument('--direct-gateway')
    args = parser.parse_args()
    if bool(args.direct_dns) != bool(args.direct_gateway):
        raise ProtocolError('直连DNS和网关必须同时配置')
    if os.environ.get('MI_AO_TENCENT_STREAM_ENABLED') != '1':
        raise ProtocolError('未明确启用腾讯流式上传')
    auth = private_json(Path.home() / '.config/mi-ao/tencent.credentials.json')
    account = private_json(args.account)
    voice_id = str(uuid.uuid4())
    socket = connect(auth, account['app_id'], voice_id,
                     Path.home() / '.local/share/mi-ao/tencent-bridge',
                     args.direct_dns, args.direct_gateway)
    if args.probe:
        socket.close(timeout=1)
        print(json.dumps(dict(handshake='ok', audio_uploaded=False)))
        return
    print(json.dumps(recognize(socket, voice_id, sys.stdin.buffer), ensure_ascii=False), flush=True)


if __name__ == '__main__':
    try:
        main()
    except ProtocolError as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
    except Exception as exc:
        print('腾讯流式请求失败（' + type(exc).__name__ + '）；不输出凭据或服务原始响应，不自动重试', file=sys.stderr)
        sys.exit(1)
