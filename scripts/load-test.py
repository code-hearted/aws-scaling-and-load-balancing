#!/usr/bin/env python3
"""Exercise this Terraform deployment at a bounded rate, from the operator's computer."""
import argparse
from collections import Counter
from datetime import datetime, timezone
from http.client import HTTPConnection, HTTPException
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
PROFILES = {"load": (4, 480), "cooldown": (0.1, 1200)}


def request(host):
    connection = HTTPConnection(host, timeout=3)
    try:
        connection.request("GET", "/index.php")
        response = connection.getresponse()
        body = response.read(4096).decode("utf-8", errors="replace")
        identity = re.search(r"^Instance: (i-[0-9a-f]+)$", body, re.MULTILINE)
        zone = re.search(r"^AZ: ([a-z0-9-]+)$", body, re.MULTILINE)
        if response.status == 200 and identity and zone:
            return identity[1], zone[1]
        raise ValueError(f"HTTP {response.status} or invalid identity")
    finally:
        connection.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", choices=PROFILES, nargs="?", default="load")
    args = parser.parse_args()
    rate, duration = PROFILES[args.profile]
    host = subprocess.check_output(
        ["terraform", "-chdir=terraform", "output", "-raw", "alb_dns"], cwd=ROOT, text=True
    ).strip()
    if not re.fullmatch(r"[a-zA-Z0-9-]+[.]([a-z0-9-]+[.])?elb[.]amazonaws[.]com", host):
        sys.exit("Expected an ALB DNS name from the deployed Terraform configuration.")
    counts, errors = Counter(), Counter()
    samples = []
    start = time.monotonic()
    started_at = datetime.now(timezone.utc).isoformat()
    print(f"{args.profile}: up to {rate} requests/s for {duration}s on {host}", file=sys.stderr, flush=True)
    try:
        while time.monotonic() - start < duration:
            tick = time.monotonic()
            try:
                instance, zone = request(host)
                counts[f"{instance} {zone}"] += 1
                samples.append(1000 * (time.monotonic() - tick))
            except (OSError, HTTPException, ValueError) as exc:
                errors[str(exc)] += 1
            # One in-flight request; skip missed slots instead of catching up.
            time.sleep(max(0, min(1 / rate - (time.monotonic() - tick), duration - (time.monotonic() - start))))
    except KeyboardInterrupt:
        print("Stopped early.", file=sys.stderr)
    samples.sort()
    print(json.dumps({
        "profile": args.profile, "started_utc": started_at,
        "elapsed_seconds": round(time.monotonic() - start, 1),
        "successful_requests": len(samples), "failed_requests": sum(errors.values()),
        "successful_p95_ms": round(samples[math.ceil(.95 * len(samples)) - 1], 2) if samples else None,
        "by_instance_and_az": dict(counts), "errors": dict(errors),
    }, indent=2))
    return 0 if samples and not errors else 1


if __name__ == "__main__":
    sys.exit(main())
