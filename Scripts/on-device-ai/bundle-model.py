#!/usr/bin/env python3
"""Xcode build phase: verified model is an offline app resource, never fetched here."""
import hashlib, json, os, pathlib, shutil, sys


def checksum(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def bundle_photo_models(resources):
    # Local experiments only. A subsequent ordinary build must not inherit an opt-in bundle.
    weights = {
        "FoodGateNextViT": "cf06b75d047dcd01cf4e0744c1f4a2c6e22966e88f806548dd3f49d4fe7f78c1",
        "DepthAnythingV2SmallF16P6": "3e9bcccc9e35ae6f9759551f481a3b77226510bd74536e059ee9780dda618381",
        "DPFNutritionRGBDepth": "b904d422947f55296d4a709a33d642346d50a2fb8d5afec3c3838f22981011c2",
    }
    directory = os.environ.get("TRAINOTE_PHOTO_MODELS_DIR")
    enabled = directory and os.environ.get("CONFIGURATION") == "Debug"
    if directory and pathlib.Path(directory).resolve() == resources.resolve():
        sys.exit("error: Keep photo model inputs outside the built app.")
    if enabled:
        for name, expected in weights.items():
            package = pathlib.Path(directory) / (name + ".mlmodelc")
            binary = package / "weights/weight.bin"
            if not binary.is_file() or not (package / "model.mil").is_file() or checksum(binary) != expected:
                sys.exit(f"error: Missing or unverified local photo model {name}")
    for name in weights:
        target = resources / (name + ".mlmodelc")
        if target.is_symlink():
            target.unlink()
        elif target.is_dir():
            shutil.rmtree(target)
        if enabled:
            shutil.copytree(pathlib.Path(directory) / target.name, target)
            print("Verified and bundled Debug photo model", name)


root=pathlib.Path(os.environ['SRCROOT'])
m=json.loads((root/'Models/manifest.json').read_text())['model']
source=root/'Models'/m['filename']
destination=pathlib.Path(os.environ['TARGET_BUILD_DIR'])/os.environ['UNLOCALIZED_RESOURCES_FOLDER_PATH']/m['filename']
bundle_photo_models(destination.parent)
if not source.exists():
    if os.environ.get('TRAINOTE_RULES_ONLY_BUILD')=='YES':
        if destination.exists(): destination.unlink()
        print('Explicit rules-only development build: no bundled model.')
        sys.exit(0)
    sys.exit('error: Missing on-device model. Run Scripts/on-device-ai/prepare.py before Release builds.')
if checksum(source)!=m['sha256']: sys.exit('error: On-device model SHA-256 mismatch')
destination.parent.mkdir(parents=True,exist_ok=True)
shutil.copyfile(source,destination)
print('Verified and bundled',m['filename'])
