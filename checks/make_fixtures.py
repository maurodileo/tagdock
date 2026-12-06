"""Generate disposable tagged MPEG frames for metadata tests."""
from pathlib import Path

root = Path("checks/original")
(root / "Unterordner").mkdir(parents=True, exist_ok=True)
audio = (bytes.fromhex("fffb90c0") + bytes(413)) * 40


def tag(version, fields):
    data = bytearray()
    for name, value in fields:
        value = bytes([0 if version == 3 else 3]) + value.encode() + bytes(1)
        data.extend(name.encode() + len(value).to_bytes(4, "big") + bytes(2) + value)
    size = bytes((len(data) >> shift) & 127 for shift in (21, 14, 7, 0))
    return b"ID3" + bytes([version, 0, 0]) + size + data


first = tag(3, [("TIT2", "Track A"), ("TPE1", "Mauro"), ("TALB", "Original"), ("TCON", "(18)"),
                ("TXXX", "Serato Marker\0Keep me")])
legacy = b"TAG" + b"Track A".ljust(30, b"\0") + b"Mauro".ljust(30, b"\0") + bytes(65)
(root / "a.mp3").write_bytes(first + audio + legacy)
(root / "Unterordner/b.MP3").write_bytes(tag(4, [("TIT2", "Track B"), ("TALB", "Release B")]) + audio)
(root / "c.mp3").write_bytes(audio)
