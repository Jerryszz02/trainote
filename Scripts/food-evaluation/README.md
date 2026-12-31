# Offline plate evaluation

The shipping build never loads experimental weights. A local Debug build can use the two precompiled models in its application resource directory. Compile each package with the target Xcode SDK and copy the resulting .mlmodelc directories to a disposable Debug app before signing or simulator installation. Do not add them to repository resources. Camera and library controls require both files and the food-estimation switch. The Mac probe uses exactly the same estimator.

Use external directories for both the original trial and a separate validation set. Check out T0MYYY/dpf-nutrition revision 05850dd44c18c12e2af4bfd7ff17e570164ea098 locally only. The repository declares [CC BY-NC 4.0](https://huggingface.co/T0MYYY/dpf-nutrition). [The terms](https://creativecommons.org/licenses/by-nc/4.0/legalcode.en) include noncommercial use, attribution, change notices and restrictions on downstream measures. Free pricing alone does not resolve these obligations. The depth package's Apache metadata does not independently establish rights for the combined pipeline. Distribution remains blocked pending review of these terms, upstream training materials, code and store restrictions.

Use the intersection of the [Nutrition5k](https://github.com/google-research-datasets/Nutrition5k) depth and RGB test IDs. Sort the positive mass and energy IDs and take zero-based indices 2 + 20i for i from 0 to 23. None occur in the original 12 plates. Use the trial's fetch-sample.py with this selection in the separate directory. Keep labels.csv, samples, compiled and predictions.csv from its original probe there. Run compare.py with the original trial root and the new directory under the original Food-101 Python environment. Only the re-export from the pinned PyTorch checkpoint is accepted. Use the following for the gated path.

    swiftc -O Trainote/Services/PlateEstimator.swift Scripts/food-evaluation/main.swift -o /tmp/plate-check
    /usr/bin/time -l /tmp/plate-check "$BLIND/compiled" "$BLIND"/samples/*.png "$TRIAL/dpf/samples/dish_1557861216.png"

Mac M5 Max, 2027-01-01. Absolute errors use the original label. P95 is nearest-rank. Bias is prediction minus label. Mixed means multiple ingredient rows, including seasonings.

| Ungated | Count | 4/4/9 MAE kcal | Median | P95 | Bias | Over 100 | Direct MAE | Mass MAE g | Carb / protein / fat MAE g |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| All | 24 | 47.57 | 42.29 | 130.77 | +5.03 | 3 | 49.08 | 32.59 | 5.31 / 5.00 / 3.92 |
| Single | 8 | 70.84 | 44.55 | 170.91 | +17.49 | 3 | 71.56 | 19.41 | 5.53 / 7.15 / 4.50 |
| Mixed | 16 | 35.94 | 18.16 | 90.39 | −1.20 | 0 | 37.83 | 39.18 | 5.20 / 3.92 / 1.33 |

For the 24 ungated images, loading the models took 400.16 ms and the first prediction took 192.80 ms. Subsequent predictions had a median of 21.69 ms and P95 of 23.60 ms. Peak resident memory was 447,889,408 bytes. These are Mac process measurements.

Against macro-derived reference energy, MAE was 51.94 kcal. The experimental Vision food screen plus output checks accepted 19/24, rejected the additional empty plate and missed five real dishes. The gated process peaked at 484,655,104 resident bytes for this run. Food-101's top labels matched zero of the current 45 database entries on the same 24 plates. There is no paired estimate of its calorie error. This blocks a model choice. Neither the selected thresholds nor the model have been validated on handheld phone photos, packaging, everyday Chinese meals or diverse non-food scenes. Keep failed cases in future comparisons.

The text library uses [USDA FoodData Central SR Legacy April 2018](https://fdc.nal.usda.gov/download-datasets/), public domain. FDC IDs are retained next to nutrient amounts. Portions are editable defaults, independent of USDA recommendations.

## Isolated simulator check

Use a fresh simulator and a separate derived data folder for this opt-in test. Keep the original PNGs and model packages outside the checkout. Set `ID` to that simulator, `DD` to its scratch build folder, and `TRIAL` and `BLIND` as above. The simulator uses the CPU for Vision and Core ML. Build and install only the disposable test bundle.

```sh
run_plate_test() {
  xcodebuild -project Trainote.xcodeproj -scheme Trainote \
    -destination "platform=iOS Simulator,id=$ID" -derivedDataPath "$DD" \
    -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO "$@"
}
run_plate_test build-for-testing
APP="$DD/Build/Products/Debug-iphonesimulator/Trainote.app"
cp -R "$TRIAL/dpf/compiled/DepthAnythingV2SmallF16P6.mlmodelc" "$TRIAL/dpf/compiled/DPFNutritionRGBDepth.mlmodelc" "$APP/"
mkdir "$APP/probe-plates"
cp "$BLIND"/samples/*.png "$APP/probe-plates/"
cp "$TRIAL/dpf/samples/dish_1557861216.png" "$APP/probe-empty.png"
run_plate_test -only-testing:TrainoteTests/NutritionUpgradeTests/testPhotoMealCreatesOneEditableSnapshotAndCanBeUndone test-without-building
```

On 2027-01-01 the opt-in end-to-end assertion **failed** on iOS 26.4.1 and 27.3 simulators. Both rejected the empty plate and all 24 real meals. A second pass on 27.3, running just the nutritional prediction for labelled plates, yielded 24 outputs with 50.62 kcal MAE, 42.57 median absolute error, +7.89 bias and three errors over 100 kcal. These diagnostic predictions never create a log entry. The app still requires the food screen. The ordinary build tests the edit and undo flow with a synthetic estimate and does not count as visual validation. Keep the detector and the model outside release until the failures, device validation, paired baseline and license review are resolved.
