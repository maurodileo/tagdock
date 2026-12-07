"""Exercise the bundled STDIO MCP server without writing to a real music library."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as temporary:
    base = Path(temporary).resolve()
    root = base / "music"
    shutil.copytree("checks/original", root)
    track = root / "a.mp3"
    original = track.read_bytes()
    outside = base / "outside.mp3"
    outside.write_bytes(original)
    (root / "link.mp3").symlink_to(outside)
    protected = root / "locked.mp3"
    protected.write_bytes(original)
    protected.chmod(0o444)
    script = "build/Tagdock.app/Contents/Resources/tagdock-mcp.pl"
    with subprocess.Popen(["perl", script, str(root)], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True, encoding="utf-8") as server:
        request_id = 0

        def rpc(method, params=None):
            global request_id
            request_id += 1
            server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": request_id,
                                          "method": method, "params": params or {}}) + "\n")
            server.stdin.flush()
            reply = json.loads(server.stdout.readline())
            assert reply["id"] == request_id, reply
            return reply["result"]

        def call(name, **arguments):
            result = rpc("tools/call", {"name": name, "arguments": arguments})
            return result if result.get("isError") else result["structuredContent"]

        assert rpc("initialize", {"protocolVersion": "2025-11-25"})["protocolVersion"] == "2025-11-25"
        assert len(rpc("tools/list")["tools"]) == 3
        assert call("apply_changes", preview_id="missing")["isError"]
        results = call("find_tracks", field="genre", query="TECHNO", match="exact", limit=1)
        assert results["matched"] == 2 and results["next_offset"] == 1, results
        second = call("find_tracks", field="genre", query="Techno", match="exact",
                      limit=1, offset=results["next_offset"])
        assert second["tracks"][0]["path"] != results["tracks"][0]["path"]

        preview = call("preview_changes", paths=["a.mp3", "../outside.mp3", "link.mp3", "locked.mp3"],
                       field="comment", value="MCP geprüft")
        assert len(preview["changes"]) == 1 and len(preview["skipped"]) == 3, preview
        assert track.read_bytes() == original
        done = call("apply_changes", preview_id=preview["preview_id"])
        assert done["saved"] == ["a.mp3"] and not done["failed"], done
        assert (Path(done["backups"]) / "a.mp3").read_bytes() == original
        assert outside.read_bytes() == original
        assert call("apply_changes", preview_id=preview["preview_id"])["isError"]
        found = call("find_tracks", field="comment", query="MCP geprüft", match="exact")
        assert found["matched"] == 1 and found["tracks"][0]["path"] == "a.mp3", found

        preview = call("preview_changes", paths=["a.mp3"], field="rating", value="4")
        track.write_bytes(original)
        done = call("apply_changes", preview_id=preview["preview_id"])
        assert not done["saved"] and len(done["failed"]) == 1, done
        assert track.read_bytes() == original
        server.stdin.close()
        assert server.wait(timeout=5) == 0

print("MCP search, paging, preview, persisted edit, verified backup and stale/protected path checks passed.")
