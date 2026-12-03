"""Check a paired unchanged-frame workload against the fixed Thread contract."""
import argparse
import json
from pathlib import Path


def compare(base, fixed):
    for key in ("seedSHA256", "collectorSHA256", "peerSHA256", "platform", "sqlite"):
        if base[key] != fixed[key]:
            raise ValueError(f"measurement identity differs: {key}")
    before, after = base["samples"], fixed["samples"]
    if not before or len(before) != len(after):
        raise ValueError("expected equally sized sample sets")
    for a, b in zip(before, after):
        for key in ("changedFrames", "redundantFrames", "answerSHA256", "durableChecks"):
            if a[key] != b[key]:
                raise ValueError(f"workload or observed outcome differs: {key}")
        if a["changedFrames"] != 1 or a["redundantFrames"] != 192:
            raise ValueError("unexpected burst input")
        if a["burstThreadRevisions"] <= 1:
            raise ValueError("baseline did not reproduce redundant commits")
        if b["burstThreadRevisions"] != 1:
            raise ValueError("fixed build must commit exactly the changed Hook")
        if a["beforeBurst"]["pageBytes"] != b["beforeBurst"]["pageBytes"]:
            raise ValueError("WAL page sizes differ")
        if not 0 < b["burstWALBytes"] < a["burstWALBytes"]:
            raise ValueError("fixed build did not reduce WAL bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    base, fixed = (json.loads(path.read_text()) for path in (args.baseline, args.candidate))
    compare(base, fixed)
    print(f"{len(fixed['samples'])} paired samples passed")
