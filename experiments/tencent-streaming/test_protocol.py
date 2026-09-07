import base64
import hashlib
import hmac
import unittest
from urllib.parse import parse_qs, urlsplit
from protocol import PCMChunks, ProtocolError, Results, signed_url


class ProtocolTests(unittest.TestCase):
    def message(self, result=None, **extra):
        data = dict(code=0, voice_id='test-session', **extra)
        if result is not None:
            data['result'] = dict(index=result[0], slice_type=result[1], voice_text_str=result[2])
        return data

    def test_partial_is_not_sendable(self):
        state = Results('test-session')
        state.accept(self.message((0, 1, '测试')))
        with self.assertRaises(ProtocolError):
            state.take_final()

    def test_corrections_order_and_exactly_once(self):
        state = Results('test-session')
        state.accept(self.message((0, 1, '编辑')))
        state.accept(self.message((0, 2, '测试。')))
        state.accept(self.message((1, 2, '发送。')))
        state.end_sent()
        state.accept(self.message(final=1))
        self.assertEqual(state.take_final(), '测试。发送。')
        with self.assertRaises(ProtocolError):
            state.take_final()

    def test_final_before_release_rejected(self):
        state = Results('test-session')
        with self.assertRaises(ProtocolError):
            state.accept(self.message(final=1))

    def test_cloud_error_cannot_send_previous_text(self):
        state = Results('test-session')
        state.accept(self.message((0, 2, '不应发送')))
        with self.assertRaises(ProtocolError):
            state.accept(dict(code=4008, voice_id='test-session'))
        with self.assertRaises(ProtocolError):
            state.take_final()

    def test_wrong_session_rejected(self):
        with self.assertRaises(ProtocolError):
            Results('test-session').accept(dict(code=0, voice_id='other'))

    def test_unsettled_and_missing_segments_rejected(self):
        state = Results('test-session')
        state.accept(self.message((0, 1, '未完成')))
        state.end_sent()
        with self.assertRaises(ProtocolError):
            state.accept(self.message(final=1))
        state = Results('test-session')
        state.accept(self.message((1, 2, '第二句')))
        state.end_sent()
        state.accept(self.message(final=1))
        with self.assertRaises(ProtocolError):
            state.take_final()

    def test_empty_rejected(self):
        state = Results('test-session')
        state.end_sent()
        state.accept(self.message(final=1))
        with self.assertRaises(ProtocolError):
            state.take_final()

    def test_packet_boundaries_and_duration_limit(self):
        chunks = PCMChunks()
        self.assertEqual(chunks.append(b'\x00' * 1000), [])
        self.assertEqual([len(x) for x in chunks.append(b'\x00' * 6000)], [6400])
        self.assertEqual(len(chunks.finish()), 600)
        with self.assertRaises(ProtocolError):
            chunks.append(b'\x00\x00')
        with self.assertRaises(ProtocolError):
            PCMChunks().append(b'\x00')
        with self.assertRaises(ProtocolError):
            PCMChunks().append(b'\x00' * 1920002)

    def test_signature_no_secret_in_url(self):
        url = signed_url('123456', 'dummy-id', 'dummy-key', 'test-session', 1000, 42)
        self.assertNotIn('dummy-key', url)
        parts = urlsplit(url)
        args = parse_qs(parts.query)
        signature = args.pop('signature')[0]
        raw = parts.netloc + parts.path + '?' + '&'.join(f'{k}={args[k][0]}' for k in sorted(args))
        expected = base64.b64encode(hmac.new(b'dummy-key', raw.encode(), hashlib.sha1).digest()).decode()
        self.assertEqual(signature, expected)
        self.assertEqual(args['engine_model_type'], ['16k_zh'])


if __name__ == '__main__':
    unittest.main()
