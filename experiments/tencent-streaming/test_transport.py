import io
import json
import queue
import tempfile
import unittest
from pathlib import Path
from protocol import ProtocolError
from stream_client import recognize, reserve


class FakeSocket:
    def __init__(self, fail=False):
        self.messages = queue.Queue()
        self.audio = []
        self.closed = False
        self.fail = fail

    def send_binary(self, data):
        self.audio.append(data)
        self.messages.put(json.dumps(dict(code=0, voice_id='test', result=dict(
            index=0, slice_type=1, voice_text_str='临时'))))

    def send(self, data):
        assert json.loads(data) == {'type': 'end'}
        if self.fail:
            self.messages.put(json.dumps(dict(code=4008, voice_id='test')))
        else:
            self.messages.put(json.dumps(dict(code=0, voice_id='test', result=dict(
                index=0, slice_type=2, voice_text_str='最终测试。'))))
            self.messages.put(json.dumps(dict(code=0, voice_id='test', final=1)))

    def recv(self):
        import websocket
        try:
            return self.messages.get(timeout=0.1)
        except queue.Empty:
            raise websocket.WebSocketTimeoutException()

    def close(self, **kwargs):
        self.closed = True


class TransportTests(unittest.TestCase):
    def test_full_duplex_final_only_and_tail(self):
        socket = FakeSocket()
        pcm = b'\x00\x00' * 3500
        result = recognize(socket, 'test', io.BytesIO(pcm))
        self.assertEqual(result['text'], '最终测试。')
        self.assertEqual(b''.join(socket.audio), pcm)
        self.assertEqual([len(x) for x in socket.audio], [6400, 600])
        self.assertTrue(socket.closed)

    def test_error_no_partial_output(self):
        socket = FakeSocket(fail=True)
        with self.assertRaises(ProtocolError):
            recognize(socket, 'test', io.BytesIO(b'\x00' * 6400))
        self.assertTrue(socket.closed)

    def test_ledger_no_retry_and_daily_cap(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            reserve('first', state)
            with self.assertRaises(ProtocolError):
                reserve('first', state)
            for index in range(999):
                reserve(str(index), state)
            with self.assertRaises(ProtocolError):
                reserve('overflow', state)


if __name__ == '__main__':
    unittest.main()
