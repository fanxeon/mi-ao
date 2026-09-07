import unittest
from direct_transport import public_addresses, route_is_direct


class DirectTransportTests(unittest.TestCase):
    def test_public_ipv4_only(self):
        self.assertEqual(public_addresses('alias.example.\n120.53.97.39\n127.0.0.1\n192.168.31.1\n120.53.97.39\n'), ['120.53.97.39'])

    def test_exact_gateway_physical_interface(self):
        self.assertTrue(route_is_direct(' gateway: 192.168.31.1\n interface: en9', '192.168.31.1'))
        self.assertFalse(route_is_direct(' gateway: 198.18.192.1\n interface: utun6', '192.168.31.1'))
        self.assertFalse(route_is_direct(' gateway: 192.168.31.1\n interface: utun6', '192.168.31.1'))
        self.assertFalse(route_is_direct(' gateway: 192.168.31.48\n interface: en9', '192.168.31.1'))


if __name__ == '__main__':
    unittest.main()
