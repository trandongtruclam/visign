"""Closed-loop load test for the inference API.

Fixed workload (seeded payload, fixed frame count) so results are comparable across
deployments (single instance vs Kubernetes vs serverless).

  python benchmark/loadtest.py --url http://localhost:8000 --target baseline \
      --levels 1 5 10 25 50 --duration 30 --repeats 3

Writes benchmark/results/<target>-<ts>.csv (per request) and -summary.csv (per level/repeat).
"""

import argparse
import asyncio
import csv
import statistics
import time
from pathlib import Path

import httpx
import numpy as np

RESULTS = Path(__file__).parent / "results"


def make_payload(frames: int, seed: int = 0) -> dict:
    rng = np.random.default_rng(seed)
    return {"keypoints": [{
        "pose": rng.random((25, 3)).round(4).tolist(),
        "left_hand": rng.random((21, 3)).round(4).tolist(),
        "right_hand": rng.random((21, 3)).round(4).tolist(),
        "face": rng.random((468, 3)).round(4).tolist(),
    } for _ in range(frames)]}


async def worker(client, url, payload, stop_at, rows, level, rep):
    while time.perf_counter() < stop_at:
        t = time.perf_counter()
        status, err, version = 0, "", ""
        try:
            r = await client.post(url, json=payload)
            status, version = r.status_code, r.headers.get("x-model-version", "")
        except Exception as e:
            err = type(e).__name__
        rows.append({"level": level, "repeat": rep, "ts": time.time(), "latency_ms": (time.perf_counter() - t) * 1000,
                     "status": status, "error": err, "model_version": version})


def summarize(rows, level, rep, duration):
    lat = [r["latency_ms"] for r in rows]
    ok = [r for r in rows if r["status"] == 200]
    pct = np.percentile(lat, [50, 95, 99]) if lat else [0, 0, 0]
    return {"level": level, "repeat": rep, "requests": len(rows), "ok": len(ok),
            "error_rate": round(1 - len(ok) / max(len(rows), 1), 4),
            "throughput_rps": round(len(ok) / duration, 2),
            "p50_ms": round(pct[0], 1), "p95_ms": round(pct[1], 1), "p99_ms": round(pct[2], 1),
            "mean_ms": round(statistics.mean(lat), 1) if lat else 0}


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://localhost:8000")
    ap.add_argument("--target", default="baseline", help="label: baseline | k8s | serverless")
    ap.add_argument("--levels", type=int, nargs="+", default=[1, 5, 10, 25, 50])
    ap.add_argument("--duration", type=int, default=30, help="seconds per level")
    ap.add_argument("--repeats", type=int, default=1)
    ap.add_argument("--frames", type=int, default=60)
    ap.add_argument("--timeout", type=float, default=30)
    ap.add_argument("--cooldown", type=int, default=5)
    a = ap.parse_args()

    payload = make_payload(a.frames)
    url = a.url.rstrip("/") + "/api/predict-keypoints"
    RESULTS.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    all_rows, summaries = [], []
    limits = httpx.Limits(max_connections=max(a.levels), max_keepalive_connections=max(a.levels))
    async with httpx.AsyncClient(timeout=a.timeout, limits=limits) as client:
        r = await client.get(a.url.rstrip("/") + "/readyz")
        print("target ready:", r.status_code, r.text)
        for rep in range(1, a.repeats + 1):
            for level in a.levels:
                rows: list = []
                stop_at = time.perf_counter() + a.duration
                await asyncio.gather(*[worker(client, url, payload, stop_at, rows, level, rep) for _ in range(level)])
                s = summarize(rows, level, rep, a.duration)
                summaries.append(s)
                all_rows += rows
                print(s, flush=True)
                await asyncio.sleep(a.cooldown)

    with open(RESULTS / f"{a.target}-{stamp}.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(all_rows[0].keys()))
        w.writeheader()
        w.writerows(all_rows)
    with open(RESULTS / f"{a.target}-{stamp}-summary.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(summaries[0].keys()))
        w.writeheader()
        w.writerows(summaries)
    print("results:", RESULTS / f"{a.target}-{stamp}-summary.csv")


if __name__ == "__main__":
    asyncio.run(main())
