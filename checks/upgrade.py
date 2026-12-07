"""Exercise the actual upgrade endpoint with MP3 and Serato-style fixtures."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.error import HTTPError
from urllib.request import Request, urlopen


def sync(value):
    return bytes((value >> shift) & 127 for shift in (21, 14, 7, 0))


def frame(name, body):
    return name.encode("ascii") + len(body).to_bytes(3, "big") + body


def old_tag(frames, tail):
    body = b"".join(frame(*item) for item in frames)
    return b"ID3\x02\x00\x00" + sync(len(body)) + body + tail


with tempfile.TemporaryDirectory() as temp:
    root = Path(temp).resolve()
    audio = Path("checks/original/c.mp3").read_bytes()
    old_tail = b"TAG" + bytes(125)
    cover = Path("checks/cover.png").read_bytes()
    serato = b"\0application/octet-stream\0\0Serato Markers2\0\xff\x00\x01"
    original = old_tag([("TT2", b"\0Older title"), ("TCO", b"\0(18)"),
                        ("TYE", b"\x00" + b"2008"),
                        ("PIC", b"\0PNG\x03\0" + cover), ("GEO", serato), ("RVA", b"\x03\x10\0\1")], audio + old_tail)
    track = root / "old.mp3"
    track.write_bytes(original)
    unknown = root / "unknown.mp3"
    unknown.write_bytes(old_tag([("ZZZ", b"opaque")], audio))
    denied = root / "protected.mp3"
    denied.write_bytes(original)
    denied.chmod(0o444)
    with subprocess.Popen(["perl", "build/Tagdock.app/Contents/Resources/server.pl"],
                          env={**os.environ, "HOME": temp, "TAGDOCK_NO_OPEN": "1"},
                          stdout=subprocess.PIPE, text=True) as server:
        url = server.stdout.readline().strip()

        def call(route, **data):
            origin = "/".join(url.split("/")[:3])
            request = Request(url + route, json.dumps(data).encode(),
                              headers={"Origin": origin, "Content-Type": "application/json"})
            with urlopen(request) as response:
                return json.load(response)

        def rejected(row, message):
            try:
                call("upgrade-id3", scan=scan, id=row["id"], stamp=row["stamp"])
            except HTTPError as error:
                assert message in json.load(error)["error"]
            else:
                raise AssertionError("Unexpected conversion")

        try:
            scan = call("open", folder=str(root))["scan"]
            items = {row["file"]: row for row in call("batch", scan=scan, **{"from": 0})["rows"]}
            old = items["old.mp3"]
            assert old["readOnly"] and old["upgradeAvailable"] and old["cover"]
            assert not items["protected.mp3"]["upgradeAvailable"]
            rejected(items["protected.mp3"], "Schreibberechtigung")
            uncommon = items["unknown.mp3"]
            uncommon_result = call("upgrade-id3", scan=scan, id=uncommon["id"], stamp=uncommon["stamp"])
            assert uncommon_result["omitted"] == ["ZZZ"]
            assert Path(uncommon_result["backup"]).read_bytes() == old_tag([("ZZZ", b"opaque")], audio)
            assert original == track.read_bytes()
            new = call("upgrade-id3", scan=scan, id=old["id"], stamp=old["stamp"])
            assert not new["readOnly"] and not new["upgradeAvailable"] and new["cover"]
            assert new["values"]["title"] == "Older title" and new["values"]["genre"] == "Techno"
            assert new["values"]["year"] == "2008" and new["omitted"] == ["RVA"]
            assert Path(new["backup"]).read_bytes() == original
            actual = track.read_bytes()
            assert actual.startswith(b"ID3\x04\0\0") and actual.endswith(audio + old_tail)
            assert b"GEOB" in actual and serato in actual and cover in actual
            assert any(entry["group"] == "Serato" for entry in new["inventory"])
            rejected(old, "seit dem Laden geändert")
            assert call("open", folder=str(root), recursive=True)["total"] == 3
        finally:
            server.terminate()
            server.wait(timeout=5)
print("ID3v2.2 migration: modern tags, original audio, cover, Serato, backup and protection verified.")
