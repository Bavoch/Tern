"""Recompress embedded PNGs after iconutil, which re-encodes iconset inputs."""

from pathlib import Path
import struct
import subprocess
import sys
import tempfile


def optimize(data, folder):
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        return data
    source, target = folder / "source.png", folder / "target.png"
    source.write_bytes(data)
    result = subprocess.run(
        [
            "magick",
            str(source),
            "-define",
            "png:compression-level=9",
            "-define",
            "png:compression-filter=5",
            str(target),
        ]
    )
    if result.returncode or target.stat().st_size >= len(data):
        return data
    check = subprocess.run(
        ["magick", "compare", "-metric", "AE", str(source), str(target), "null:"],
        stderr=subprocess.PIPE,
    )
    return data if check.returncode else target.read_bytes()


path = Path(sys.argv[1])
original = path.read_bytes()
if original[:4] != b"icns" or int.from_bytes(original[4:8], "big") != len(original):
    raise ValueError("Invalid ICNS header")
offset = 8
output = bytearray()
with tempfile.TemporaryDirectory() as tmp:
    while offset < len(original):
        kind, size = struct.unpack_from(">4sI", original, offset)
        if size < 8 or offset + size > len(original):
            raise ValueError("Invalid ICNS chunk")
        payload = optimize(original[offset + 8 : offset + size], Path(tmp))
        output.extend(struct.pack(">4sI", kind, 8 + len(payload)))
        output.extend(payload)
        offset += size
path.write_bytes(struct.pack(">4sI", b"icns", 8 + len(output)) + output)
