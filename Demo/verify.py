"""Check the included files, or pass the unzipped Mont-Blanc folder to verify all four tiles."""
import hashlib
import json
from pathlib import Path
import sys
import wave
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
DIGESTS = json.loads((HERE / "checksums.json").read_text())


def verify(folder, name, digest):
    path = folder / name
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f"Unexpected contents in {name}")
    return path


def main():
    if len(sys.argv) > 2:
        raise SystemExit("Usage: python3 Demo/verify.py [Mont-Blanc]")
    for name, digest in DIGESTS["audio"].items():
        path = verify(HERE.parent / "Avenue", name, digest)
        with wave.open(str(path), "rb") as stem:
            if stem.getparams()[:4] != (2, 2, 48000, 1440000):
                raise ValueError(f"Unexpected stereo PCM format in {name}")

    for name, digest in DIGESTS["fixture"].items():
        if not name.endswith(".hgt"):
            verify(HERE, name, digest)
        if len(sys.argv) == 2:
            verify(Path(sys.argv[1]), name, digest)

    gpx = ET.parse(HERE / "Mont-Blanc.gpx")
    if len(gpx.findall(".//{*}trkpt")) != 1182 or len(gpx.findall(".//{*}trkseg")) != 3:
        raise ValueError("Unexpected trail geometry")
    if gpx.findall(".//{*}time"):
        raise ValueError("The public fixture must be untimed")
    camera = json.loads((HERE / "RidgeKeys.json").read_text())
    times = [k["time"] for k in camera["keys"]]
    if len(times) != 9 or times != sorted(set(times)) or (times[0], times[-1]) != (0, 1):
        raise ValueError("Expected nine ordered camera keys")
    print("Verified 1,182 trail points, nine camera keys and two stereo layers.")
    if len(sys.argv) == 2:
        print("Verified all four public SRTM tiles and the extracted demo files.")


if __name__ == "__main__":
    main()
