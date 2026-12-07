"""Check mixed-format browsing, opt-in bitrate probing and MP3-only editing."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from urllib.error import HTTPError
from urllib.request import Request, urlopen
import wave

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory).resolve()
    shutil.copyfile("checks/original/a.mp3", root / "test.MP3")
    wav = root / "quality test.wav"
    with wave.open(str(wav), "wb") as audio:
        audio.setparams((2, 2, 44100, 0, "NONE", "not compressed"))
        audio.writeframes(bytes(44100 * 4))
    original = wav.read_bytes()
    with subprocess.Popen(["perl", "build/Tagdock.app/Contents/Resources/server.pl"],
                          env={**os.environ, "HOME": directory, "TAGDOCK_NO_OPEN": "1"},
                          stdout=subprocess.PIPE, text=True) as server:
        try:
            url = server.stdout.readline().strip()
            origin = "/".join(url.split("/")[:3])

            def call(route, **data):
                req = Request(url + route, json.dumps(data).encode(),
                              headers={"Origin": origin, "Content-Type": "application/json"})
                with urlopen(req) as response:
                    return json.load(response)

            scan = call("open", folder=str(root))["scan"]
            first = call("batch", scan=scan, **{"from": 0})["rows"]
            assert {row["fileFormat"] for row in first} == {"MP3", "WAV"}
            assert all("bitrate" not in row for row in first)
            wave_row = next(row for row in first if row["fileFormat"] == "WAV")
            assert wave_row["readOnly"] and not wave_row.get("error")
            rates = call("audio-info", scan=scan, **{"from": 0})["rows"]
            wave_rate = next(row["bitrate"] for row in rates if row["id"] == wave_row["id"])
            assert wave_rate == (1411 if sys.platform == "darwin" else None), rates
            full = call("batch", scan=scan, bitrate=True, **{"from": 0})["rows"]
            assert [row["bitrate"] for row in full] == [row["bitrate"] for row in rates]
            try:
                call("write", scan=scan, id=wave_row["id"], field="genre", value="Test")
            except HTTPError as error:
                assert "Nur MP3" in json.load(error)["error"]
            else:
                raise AssertionError("WAV must be write-protected")
            assert wav.read_bytes() == original
        finally:
            server.terminate()
            server.wait(timeout=5)

print("Audio format, opt-in bitrate and non-MP3 write protection verified.")
