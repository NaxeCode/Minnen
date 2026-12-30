"""Run Minnen's ground shader in headless Chrome. Requires Lime, Flixel and
flixel-addons. Set CHROME to override the macOS Chrome executable.
Chrome uses SwiftShader for software WebGL rendering on the CPU.
This check does not exercise hardware GPU drivers.
Deltas are WebGL minus sprite in pixels. Exit 0: aligned, 1: drift, 2: invalid run.
"""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import threading

HERE = Path(__file__).resolve().parent
LIMIT = 0.5  # logical screen pixels, Euclidean distance


def capture(injection):
    chrome = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    subprocess.run(["lime", "build", "html5"], cwd=HERE, check=True, stdout=subprocess.PIPE,
                   stderr=subprocess.STDOUT)
    ready = threading.Event()

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            if self.path != "/result":
                return self.send_error(404)
            self.server.result = self.rfile.read(int(self.headers["Content-Length"]))
            self.send_response(204)
            self.end_headers()
            ready.set()

    handler = partial(Handler, directory=HERE / "export/html5/bin")
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server, tempfile.TemporaryDirectory() as profile:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}/?{injection}"
        command = [chrome, "--headless", "--no-first-run", "--disable-background-networking",
                   "--use-angle=swiftshader", "--enable-unsafe-swiftshader",
                   f"--user-data-dir={profile}", url]
        try:
            with tempfile.TemporaryFile() as log, subprocess.Popen(command, stderr=log) as browser:
                try:
                    if not ready.wait(20):
                        log.seek(0)
                        raise ValueError("no WebGL result within 20 seconds\n" + log.read().decode(errors="replace"))
                    return json.loads(server.result)
                finally:
                    browser.terminate()
        finally:
            server.shutdown()


def report(rows):
    if isinstance(rows, str):
        raise ValueError(rows)
    if len(rows) != 24 or not any(None not in row["gpu"] for row in rows):
        raise ValueError("incomplete or unreadable WebGL capture")
    failures = 0
    for row in rows:
        x, y = row["cpu"]
        u, v = row["gpu"]
        label = f'{row["mode"]:6} {row["zoom"]:.2f} {row["anchor"]:13}'
        if u is None or v is None:
            print(f"{label} DRIFT marker missing")
            failures += 1
            continue
        error = math.hypot(u - x, v - y)
        drift = error > LIMIT
        failures += drift
        print(f"{label} CPU=({x:.4f},{y:.4f}) WebGL=({u:.4f},{v:.4f}) "
              f"delta=({u-x:+.4f},{v-y:+.4f}) error={error:.6f}px{' DRIFT' if drift else ''}")
    print(f"{failures}/{len(rows)} over {LIMIT} px or missing")
    return int(failures > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--inject", choices=["radius", "sprite"], default="",
                        help="add 80 to shader radius or 1 px to the mid sprite's x projection")
    args = parser.parse_args()
    try:
        raise SystemExit(report(capture(args.inject)))
    except subprocess.CalledProcessError as exc:
        parser.error(exc.stdout.decode())
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
