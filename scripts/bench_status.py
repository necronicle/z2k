#!/usr/bin/env python3
"""Compare /status on synthetic configs in two trusted local Z2K trees."""

import argparse
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import tempfile
import time


def measure(shell, root, directory):
    environ = {
        "PATH": os.environ["PATH"],
        "ZAPRET2_DIR": str(directory),
        "CONFIG_DIR": str(directory),
        "CONFIG_FILE": str(directory / "config"),
        "INIT_SCRIPT": str(directory / "absent"),
        "REQUEST_METHOD": "GET",
        "HTTP_HOST": "192.168.1.1",
        "HTTP_X_Z2K_PANEL": "1",
        "PATH_INFO": "/status",
    }
    start = time.monotonic_ns()
    result = subprocess.run(
        [shell, root / "webpanel/cgi/api.sh"],
        env=environ,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        check=True,
        timeout=20,
    )
    elapsed = (time.monotonic_ns() - start) / 1_000_000
    header, body = result.stdout.split(b"\r\n\r\n", 1)
    if not header.startswith(b"Status: 200 "):
        raise RuntimeError(f"{root}: CGI failed")
    payload = json.loads(body)
    if not payload.get("ok") or payload["toggles"]["auto_update"] != "0":
        raise RuntimeError(f"{root}: final flag was not read")
    return payload["toggles"], elapsed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("--candidate", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--shell", default="ash", help="path to the shell executable")
    parser.add_argument("--samples", type=int, default=30)
    args = parser.parse_args()
    if args.samples < 1:
        parser.error("--samples must be positive")
    roots = [args.baseline, args.candidate]
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        config = directory / "config"
        for rows in (150, 1000):
            config.write_text(
                "ENABLED=1\nGAME_WARP_ENABLED=0\n"
                + "".join(f"EXTRA_KEY_{i}={'a' * 68}\n" for i in range(rows))
                + "Z2K_AUTO_UPDATE_ENABLED=0\n",
                encoding="ascii",
            )
            runs = [[], []]
            # Alternate the order so the first tree does not pay all warmup costs.
            for i in range(args.samples + 3):
                previous = None
                for index in ((0, 1) if i % 2 else (1, 0)):
                    flags, elapsed = measure(args.shell, roots[index], directory)
                    if previous is not None and previous != flags:
                        raise RuntimeError("the two /status responses disagree on flags")
                    previous = flags
                    if i >= 3:
                        runs[index].append(elapsed)
            print(f"{config.stat().st_size} bytes, {args.samples} samples per tree")
            for root, times in zip(roots, runs):
                p95 = sorted(times)[math.ceil(0.95 * len(times)) - 1]
                print(f"  {root}: median {statistics.median(times):.2f} ms, p95 {p95:.2f} ms")


if __name__ == "__main__":
    main()
