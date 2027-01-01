#!/usr/bin/env python3
"""Score the two disjoint 24-plate runs from plate-check or the isolated XCTest log."""
import argparse
import csv
import math
import statistics
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dpf", type=Path)
    parser.add_argument("log", type=Path)
    args = parser.parse_args()
    ids = set((args.dpf / "depth_test_ids.txt").read_text().split())
    ids.intersection_update((args.dpf / "rgb_test_ids.txt").read_text().split())
    with (args.dpf / "metadata.csv").open() as source:
        truth = {r["dish_id"]: float(r["total_calories"]) for r in csv.DictReader(source)
                 if r["dish_id"] in ids and float(r["total_mass_g"]) > 0 and float(r["total_calories"]) > 0}
    ordered = sorted(truth)
    results = {}
    for line in args.log.read_text().splitlines():
        fields = line.removeprefix("Public meal probe ").split()
        if not fields or not fields[0].startswith("dish_") or not fields[0].endswith(".png"):
            continue
        name = Path(fields[0]).stem
        if name in results:
            parser.error(f"Duplicate measurement for {name}")
        if fields[1:] in (["skipped", "noFood"], ["rejected"]):
            results[name] = None
        elif len(fields) == 2 and math.isfinite(value := float(fields[1])) and value > 0:
            results[name] = value
        else:
            parser.error(f"Invalid measurement for {name}")
    for cohort, start in (("original", 2), ("held-out", 10)):
        names = [ordered[start + 20 * i] for i in range(24)]
        if missing := set(names).difference(results):
            parser.error(f"Missing measurements for {sorted(missing)}")
        errors = [abs(results[n] - truth[n]) for n in names if results[n] is not None]
        mae = f"{statistics.mean(errors):.2f} kcal" if errors else "unavailable"
        print(f"{cohort}: {len(errors)}/24 accepted, MAE {mae}, {sum(e > 100 for e in errors)} over 100 kcal")


if __name__ == "__main__":
    main()
