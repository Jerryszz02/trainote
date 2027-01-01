# Offline plate evaluation

Trainote can run all three Core ML models inside a local Debug app. NextViT checks for food or drink. Depth Anything V2 Small estimates depth. DPF predicts weight and the three macronutrients from the full image and depth. Calories use 4/4/9. The app never fetches models or sends photos out for inference. Camera and library controls require all three models and the food-estimation switch. The ordinary build has no photo models. Release ignores the opt-in build setting and hides the controls.

## Results on public images

On 2027-01-01 the old Vision screen accepted 19/24 real plates on Mac and 0/24 on both iOS simulators. The iOS 27.3 nutritional stage alone produced 24 outputs with 50.62 kcal mean absolute error (MAE). The new screen uses the same NextViT weights on Mac and iOS. Both the 384 × 384 central crop and its horizontal reflection must favor food. Ties, non-finite scores, invalid images and implausible nutrition outputs cannot create a record.

| Nutrition5k sample | Accepted on each platform | Mac MAE, kcal | Simulator MAE, kcal | Errors over 100 kcal on each platform |
| --- | --- | --- | --- | --- |
| First 12 plates | 12/12 | 56.93 | 57.97 | 3 |
| Original comparison | 23/24 | 47.62 | 50.75 | 3 |
| Separate evaluation after detector selection | 22/24 | 79.62 | 79.22 | 6 |

MAE uses only accepted plates and the dataset's `total_calories`. Rejections remain in the coverage denominator. Both app tests (iOS 26.4.1 and 27.3) agreed on all 48 comparison plates. The first 12 were measured by a separate command-line probe. The three rejected dishes were `1558639482`, `1558641200` and `1559844458`. No photo was written to a food record.

The empty plate `dish_1557861216` and 25 non-food controls were all rejected. These are regression checks. The document image `page.png` helped select the mirror check, so this set cannot establish an independent false-positive rate. No handheld iPhone photos, packaging or representative Chinese meal sample have been validated. The Mac process peaked at 794,427,392 resident bytes over 111 images including the Food-101 and coffee probes. Device memory, performance and accuracy still require measurement.

## Local setup

Keep the checkpoints, compiled models, test images and logs outside the checkout. Use [Daniel Bourke's NextViT v1](https://huggingface.co/mrdbourke/food-not-food-classifier-nextvit-v1/tree/991ca4618a15dda286db900cb7e661a85b5f2e59) `model.safetensors` and the two Core ML packages from [DPF-Nutrition](https://huggingface.co/T0MYYY/dpf-nutrition/tree/05850dd44c18c12e2af4bfd7ff17e570164ea098). Set `CHECKPOINT` to the checkpoint path, `TRIAL` to the original trial directory and `WORK` to fresh local scratch space. The converter checks the source checksum. The Xcode phase checks each compiled weight file before copying the three directories into the Debug app.

Conversion was tested with Python 3.11, torch 2.8.0, torchvision 0.23.0, timm 1.0.27, coremltools 9.0, numpy 1.26.4, pillow 11.3.0 and safetensors 0.8.0. Core ML Tools warns that this Torch release is newer than its tested range. Verify the outputs after any toolchain change.

```sh
MODELS="$WORK/compiled"
mkdir -p "$MODELS"
python3 Scripts/food-evaluation/convert_detector.py "$CHECKPOINT" "$WORK"
for model in "$WORK/FoodGateNextViT.mlpackage" "$TRIAL"/dpf/coreml/*.mlpackage; do
  xcrun coremlcompiler compile "$model" "$MODELS"
done
```

The NextViT model card identifies Apache-2.0. DPF declares [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/legalcode.en). Free pricing alone does not establish permission to distribute the pipeline. Review the upstream training materials, code, attribution, modification notices, noncommercial terms and store restrictions before any distribution.

## Reproduce the comparison

Intersect the [Nutrition5k](https://github.com/google-research-datasets/Nutrition5k) depth and RGB test IDs, retain positive mass and energy, then sort by ID. Take zero-based indices `2 + 20i` for `BLIND` and `10 + 20i` for `HELDOUT` with `i` from 0 through 23. The two sets and the initial 12 are disjoint. Use the original trial's `fetch-sample.py` with each selection and save the public overhead RGB files as `samples/dish_<id>.png` under each root. Use the original `metadata.csv` and split files to score both sets. Prepare `NEGATIVE` with all 25 PNG and JPG files in scikit-image 0.25.2's `skimage/data` directory excluding `coffee.png`.

```sh
swiftc -O Trainote/Services/PlateEstimator.swift Scripts/food-evaluation/main.swift -o "$WORK/plate-check"
"$WORK/plate-check" "$MODELS" "$BLIND"/samples/*.png "$HELDOUT"/samples/*.png \
  "$TRIAL/dpf/samples/dish_1557861216.png" "$NEGATIVE"/* > "$WORK/mac.log"
python3 Scripts/food-evaluation/score_plates.py "$TRIAL/dpf" "$WORK/mac.log"
```

Use a fresh simulator `ID` and a separate derived data folder `DD`. The simulator runs Core ML on CPU. Use the project's normal engine setup first. The fixture test fails if any of the 26 controls is accepted or either plate set drops below 19/24. Ordinary builds skip that test.

```sh
run_plate_test() {
  xcodebuild -project Trainote.xcodeproj -scheme Trainote \
    -destination "platform=iOS Simulator,id=$ID" -derivedDataPath "$DD" \
    TRAINOTE_PHOTO_MODELS_DIR="$MODELS" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO "$@"
}
run_plate_test build-for-testing
APP="$DD/Build/Products/Debug-iphonesimulator/Trainote.app"
mkdir -p "$APP/probe-plates" "$APP/probe-heldout" "$APP/probe-negative"
cp "$BLIND"/samples/*.png "$APP/probe-plates/"
cp "$HELDOUT"/samples/*.png "$APP/probe-heldout/"
cp "$TRIAL/dpf/samples/dish_1557861216.png" "$NEGATIVE"/* "$APP/probe-negative/"
xcrun simctl bootstatus "$ID" -b
xcrun simctl install "$ID" "$APP"
run_plate_test -only-testing:TrainoteTests/NutritionUpgradeTests/testIsolatedOfflinePhotoPipeline \
  test-without-building > "$WORK/simulator.log" 2>&1
python3 Scripts/food-evaluation/score_plates.py "$TRIAL/dpf" "$WORK/simulator.log"
```

The optional picker UI test ran on a disposable iOS 26.4.1 simulator. Import `dish_1558375667.png` as its newest asset using `xcrun simctl addmedia`. Set `TRAINOTE_PUBLIC_MEAL_TEST=1` in the UI test runner's environment. Run `DailyUseUpgradeUITests/testIsolatedPhotoPickerSavesAndUndoesMeal`. It selects the newest photo twice, undoes the first entry, then renames the second and checks for a single saved record. Never enable it on a personal library.

## Earlier nutrition-only comparison

The original `compare.py` compares the 24 `BLIND` labels and predictions from the trial's nutritional probe and the re-exported Food-101 checkpoint. Run it under the Food-101 Python environment with `"$TRIAL" "$BLIND"`. The following Mac M5 Max results exclude screening. P95 is nearest-rank. Bias is prediction minus label. Mixed means multiple ingredient rows, including seasonings.

| Ungated | Count | 4/4/9 MAE kcal | Median | P95 | Bias | Over 100 | Direct MAE | Mass MAE g | Carb / protein / fat MAE g |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| All | 24 | 47.57 | 42.29 | 130.77 | +5.03 | 3 | 49.08 | 32.59 | 5.31 / 5.00 / 3.92 |
| Single | 8 | 70.84 | 44.55 | 170.91 | +17.49 | 3 | 71.56 | 19.41 | 5.53 / 7.15 / 4.50 |
| Mixed | 16 | 35.94 | 18.16 | 90.39 | −1.20 | 0 | 37.83 | 39.18 | 5.20 / 3.92 / 1.33 |

For the 24 ungated images, loading the models took 400.16 ms and the first prediction took 192.80 ms. Subsequent predictions had a median of 21.69 ms and P95 of 23.60 ms. Peak resident memory was 447,889,408 bytes. These are Mac process measurements.

Against macro-derived reference energy, MAE was 51.94 kcal. The Food-101 re-export's top labels matched zero of the current 45 database entries on the same 24 plates. A paired common-portion comparison is still unavailable.

The text library uses [USDA FoodData Central SR Legacy April 2018](https://fdc.nal.usda.gov/download-datasets/), public domain. FDC IDs are retained next to nutrient amounts. Portions are editable defaults, independent of USDA recommendations.
