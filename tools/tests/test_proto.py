"""Kiểm tra tools/tvtouch_proto.py với protocol/test-vectors. Chạy: python3 -m unittest discover tools/tests"""
import json
import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import tvtouch_proto as p  # noqa: E402

TV = os.path.join(ROOT, "protocol", "test-vectors")


def load(name):
    with open(os.path.join(TV, name), encoding="utf-8") as f:
        return json.load(f)


class VectorTests(unittest.TestCase):
    def test_udp_valid_roundtrip(self):
        for v in load("udp_packets.json")["valid"]:
            raw = bytes.fromhex(v["hex"])
            pkt = p.TouchPacket.decode(raw)
            self.assertEqual(pkt.seq, v["decoded"]["seq"])
            self.assertEqual(pkt.capture_us, v["decoded"]["captureTimeUs"])
            self.assertEqual(len(pkt.points), len(v["decoded"]["points"]))
            self.assertEqual(pkt.encode(), raw, v["name"])

    def test_udp_invalid(self):
        for v in load("udp_packets.json")["invalid"]:
            with self.assertRaises(ValueError, msg=v["name"]) as cm:
                p.TouchPacket.decode(bytes.fromhex(v["hex"]))
            self.assertEqual(str(cm.exception), v["reason"], v["name"])

    def test_session_keys(self):
        d = load("crypto_session.json")
        for s in d["sessions"]:
            ns, nh = bytes.fromhex(s["nonceSensorHex"]), bytes.fromhex(s["nonceHostHex"])
            k = p.SessionKeys.derive(bytes.fromhex(s["pairingSecretHex"]), ns, nh)
            self.assertEqual(k.tcp_key.hex(), s["tcpKeyHex"])
            self.assertEqual(k.udp_salt.hex(), s["udpSaltHex"])
            self.assertEqual(p.confirm_mac(k, b"S", ns, nh, s["hostId"], s["deviceId"]), s["macSensorB64u"])
            self.assertEqual(p.confirm_mac(k, b"H", ns, nh, s["hostId"], s["deviceId"]), s["macHostB64u"])
        for c in d["codePairing"]:
            self.assertEqual(p.code_pairing_secret(c["code"], c["hostId"]).hex(), c["pairingSecretHex"])
        u = p.PairingUri.parse(d["pairingUri"]["uri"])
        self.assertEqual((u.host, u.port, u.host_id, u.secret.hex(), u.name),
                         (d["pairingUri"]["host"], 47800, d["pairingUri"]["hostId"], d["pairingUri"]["secretHex"], "Phòng khách"))

    def test_udp_encrypted(self):
        d = load("udp_encrypted.json")
        k = p.SessionKeys(b"", bytes.fromhex(d["udpKeyHex"]), b"", bytes.fromhex(d["udpSaltHex"]))
        for g in d["datagrams"]:
            self.assertEqual(p.seal_udp(k, bytes.fromhex(g["plainHex"])).hex(), g["datagramHex"])
            self.assertEqual(p.open_udp(k, bytes.fromhex(g["datagramHex"])).hex(), g["plainHex"])
        for t in d["tampered"]:
            with self.assertRaises(Exception):
                p.open_udp(k, bytes.fromhex(t["datagramHex"]))

    def test_tcp_frames(self):
        d = load("tcp_frames.json")
        key = bytes.fromhex(d["tcpKeyHex"])
        for f in d["encrypted"]:
            self.assertEqual(p.frame_seal(key, json.loads(f["json"]), bytes.fromhex(f["nonceHex"])).hex(), f["frameHex"])
        for f in d["plaintext"]:
            self.assertEqual(p.frame_plain(json.loads(f["json"])).hex(), f["frameHex"])

    def test_coords(self):
        for c in load("coords.json")["normalize"]:
            self.assertEqual(p.to_u16(c["value"]), c["u16"])


if __name__ == "__main__":
    unittest.main()
