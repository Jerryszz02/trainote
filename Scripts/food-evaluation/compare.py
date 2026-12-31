"""Offline only. Input directories are outside the repository. No image leaves the machine."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
from statistics import mean, median


def read(path):
    with path.open() as handle:
        return {r["dish_id"]: r for r in csv.DictReader(handle)}


def metrics(errors):
    absolute = sorted(map(abs, errors))
    return [round(x, 2) for x in (mean(absolute), median(absolute),
                                   absolute[math.ceil(.95 * len(errors)) - 1], mean(errors))]


def energy(record):
    return 4 * (float(record["carb_g"]) + float(record["protein_g"])) + 9 * float(record["fat_g"])


def classify(model, samples):
    import numpy as np
    import onnxruntime as ort
    from PIL import Image
    checkpoint = model / "from_checkpoint.onnx"
    assert hashlib.sha256(checkpoint.read_bytes()).hexdigest() == (
        "5ce3a9ba951dfa81486ae241e2a0c43e8bd2664dbf739f94504ce6f1a032129c")
    classes = sorted(json.loads((model / "manifest.json").read_text())["labels"])
    session = ort.InferenceSession(str(checkpoint), providers=["CPUExecutionProvider"])
    for path in samples:
        image = Image.open(path).convert("RGB")
        w, h = image.size
        image = image.resize((int(w*256/min(w,h)), int(h*256/min(w,h))), Image.Resampling.BILINEAR)
        x, y = round((image.width-224)/2), round((image.height-224)/2)
        data = np.array(image.crop((x, y, x+224, y+224)), dtype=np.float32) / 255
        data = (data - [.485, .456, .406]) / [.229, .224, .225]
        logits = session.run(None, {"input": data.transpose(2, 0, 1)[None].astype(np.float32)})[0]
        yield path.stem, classes[np.argmax(logits)].replace("_", " ")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("trial", type=Path)
    parser.add_argument("blind", type=Path)
    args = parser.parse_args()
    dpf = args.trial / "dpf"
    truth = read(args.blind / "labels.csv")
    predictions = read(args.blind / "predictions.csv")
    assert truth.keys() == predictions.keys() and len(truth) == 24
    assert not truth.keys() & read(dpf / "labels.csv").keys()
    ids = set((dpf / "depth_test_ids.txt").read_text().split()) & set(
        (dpf / "rgb_test_ids.txt").read_text().split())
    metadata = read(dpf / "metadata.csv")
    positive = [k for k in sorted(ids) if float(metadata[k]["total_calories"]) > 0
                and float(metadata[k]["total_mass_g"]) > 0]
    assert set(truth) == {positive[2 + i*20] for i in range(24)}
    # Class lookup against the actual shipping aliases. Missing matches remain unrecorded.
    import re
    db = (Path(__file__).resolve().parents[2] / "Trainote/Services/FoodLookup.swift").read_text()
    library = {}
    for g, names, c, p, f in re.findall(
            r'\.init\(\d+, (\d+), "([^"]+)", ([\d.]+), ([\d.]+), ([\d.]+)\)', db):
        for alias in names.split("|"):
            library[alias] = float(g)/100 * (4*float(c)+4*float(p)+9*float(f))
    assert library
    names = dict(classify(args.trial / "food101", (args.blind / "samples").glob("*.png")))
    assert names.keys() == truth.keys()
    for label, select in (("all", lambda r: True), ("single", lambda r: ";" not in r["ingredients"]),
                          ("mixed", lambda r: ";" in r["ingredients"])):
        group = [k for k in truth if select(truth[k])]
        print(label, len(group), "MAE median P95 bias")
        for actual, predicted in [("total_mass_g", "mass_g"), ("carb_g", "carb_g"),
                                  ("protein_g", "protein_g"), ("fat_g", "fat_g"),
                                  ("total_calories", "calories")]:
            print(predicted, metrics([float(predictions[k][predicted])-float(truth[k][actual]) for k in group]))
        errors = [energy(predictions[k])-float(truth[k]["total_calories"]) for k in group]
        print("4/4/9 vs label", metrics(errors), "over 100", sum(abs(e)>100 for e in errors))
        print("4/4/9 vs macros", metrics([energy(predictions[k])-energy(truth[k]) for k in group]))
        lookup = [library[names[k]]-float(truth[k]["total_calories"]) for k in group if names[k] in library]
        print("lookup matches", len(lookup), metrics(lookup) if lookup else "no matched comparison")


if __name__ == "__main__":
    main()
