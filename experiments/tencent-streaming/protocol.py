"""Tencent realtime protocol core. No network, credentials, UI or audio playback.

Protocol: https://cloud.tencent.com/document/api/1093/48982
Only a completed stream may produce sendable text; partials are never commands.
"""
import base64
import hashlib
import hmac
from urllib.parse import urlencode


class ProtocolError(Exception):
    pass


def signed_url(app_id, secret_id, secret_key, voice_id, timestamp, nonce):
    if not str(app_id).isascii() or not str(app_id).isdigit():
        raise ProtocolError('需要有效的腾讯 AppID')
    if not secret_id or not secret_key or not voice_id:
        raise ProtocolError('缺少连接参数')
    params = dict(engine_model_type='16k_zh', expired=timestamp + 300,
                  needvad=1, nonce=nonce, secretid=secret_id,
                  timestamp=timestamp, voice_format=1, voice_id=voice_id)
    ordered = sorted(params.items())
    authority = 'asr.cloud.tencent.com/asr/v2/' + str(app_id)
    raw = authority + '?' + '&'.join(f'{k}={v}' for k, v in ordered)
    signature = base64.b64encode(hmac.new(
        secret_key.encode(), raw.encode(), hashlib.sha1).digest()).decode()
    return 'wss://' + authority + '?' + urlencode(ordered + [('signature', signature)])


class Results:
    def __init__(self, voice_id):
        self.voice_id = voice_id
        self.stable = {}
        self.partial = {}
        self.ended = False
        self.final = False
        self.failed = False
        self.delivered = False

    def end_sent(self):
        self.ended = True

    def accept(self, message):
        if self.failed:
            raise ProtocolError('本次流已失败')
        try:
            if message.get('code') != 0 or message.get('voice_id') != self.voice_id:
                raise ProtocolError('云端错误或会话不匹配')
            if self.final:
                raise ProtocolError('终态后收到额外结果')
            result = message.get('result')
            if result is not None:
                index, kind = result.get('index'), result.get('slice_type')
                text = result.get('voice_text_str')
                if type(index) is not int or index < 0 or kind not in (0, 1, 2) or not isinstance(text, str):
                    raise ProtocolError('云端结果格式无效')
                if kind == 2:
                    if index in self.stable and self.stable[index] != text:
                        raise ProtocolError('稳态结果冲突')
                    self.stable[index] = text
                    self.partial.pop(index, None)
                elif index not in self.stable:
                    self.partial[index] = text
            if message.get('final') == 1:
                if not self.ended or self.partial:
                    raise ProtocolError('音频未结束或结果尚未完整')
                self.final = True
        except ProtocolError:
            self.failed = True
            raise

    def take_final(self):
        if self.failed or not self.final or self.delivered:
            raise ProtocolError('没有可提交的最终结果')
        indexes = sorted(self.stable)
        if indexes != list(range(len(indexes))):
            raise ProtocolError('结果缺段')
        text = ''.join(self.stable[i] for i in indexes).strip()
        if not text:
            raise ProtocolError('转写为空')
        self.delivered = True
        return text


class PCMChunks:
    """16 kHz mono PCM16, 200 ms packets; bounded to 60 seconds per press."""
    def __init__(self):
        self.buffer = bytearray()
        self.total = 0
        self.closed = False

    def append(self, data):
        if self.closed or len(data) % 2:
            raise ProtocolError('PCM 状态或字节数无效')
        if self.total + len(data) > 60 * 32000:
            raise ProtocolError('超过单次 60 秒限制')
        self.total += len(data)
        self.buffer.extend(data)
        packets = []
        while len(self.buffer) >= 6400:
            packets.append(bytes(self.buffer[:6400]))
            del self.buffer[:6400]
        return packets

    def finish(self):
        if self.closed:
            raise ProtocolError('重复结束录音')
        self.closed = True
        tail = bytes(self.buffer)
        self.buffer.clear()
        return tail
