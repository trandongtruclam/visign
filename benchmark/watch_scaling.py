"""Record HPA / replica counts over time while a load test runs, to measure
scale-out and scale-in times.

  python benchmark/watch_scaling.py --ns visign-dev --seconds 600
"""

import argparse
import csv
import json
import subprocess
import time
from pathlib import Path


def kubectl_json(*args):
    return json.loads(subprocess.check_output(["kubectl", *args, "-o", "json"], text=True))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ns", default="visign-dev")
    ap.add_argument("--deploy", default="model-api")
    ap.add_argument("--seconds", type=int, default=600)
    ap.add_argument("--interval", type=float, default=2)
    a = ap.parse_args()
    out = Path(__file__).parent / "results" / f"scaling-{time.strftime('%Y%m%d-%H%M%S')}.csv"
    out.parent.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    with open(out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["t_s", "desired", "current", "ready", "cpu_util_pct"])
        while time.time() - t0 < a.seconds:
            try:
                hpa = kubectl_json("-n", a.ns, "get", "hpa", a.deploy)
                dep = kubectl_json("-n", a.ns, "get", "deploy", a.deploy)
                cpu = next((m["resource"]["current"].get("averageUtilization") for m in hpa["status"].get("currentMetrics") or []
                            if m.get("type") == "Resource"), None)
                row = [round(time.time() - t0, 1), hpa["status"].get("desiredReplicas"),
                       dep["status"].get("replicas"), dep["status"].get("readyReplicas", 0), cpu]
                w.writerow(row)
                f.flush()
                print(row, flush=True)
            except subprocess.CalledProcessError as e:
                print("kubectl error", e)
            time.sleep(a.interval)
    print("written", out)


if __name__ == "__main__":
    main()
