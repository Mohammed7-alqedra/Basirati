# Basirati AI — full currency package with Colab distance

The supplied basirati_full_currency.zip is the current detection package.
Four matching model binaries are bundled directly in assets with their ordered labels:
- yolo11n.tflite + labels.txt: general objects (the ZIP requires this same model).
- campus9_float32.tflite + campus9_labels.txt: stairs and eight campus classes.
- helper_float32.tflite + helper_labels.txt: handrail while stairs are present.
- currency_float32.tflite + currency_labels.txt: Jordanian banknotes and coins.

The obsolete independent stairs-only model and old experimental detector are not used.
StairsAlert confirms stairs in two of three campus checks; campus runs every third frame.
Helper checks handrails while stairs are confirmed. Money checks up to six frames and
requires matching results in two of the last three. RoomReader uses on-device ML Kit OCR.

## Controls

- Volume Up, short: read a four-digit room number.
- Volume Up, long (600 ms): describe general and campus objects and available distances.
- Volume Down, single: recognize currency pieces.
- Volume Down, double (400 ms): speak total in dinars and piasters.

## Depth

The existing independent Colab depth-only backend is retained (Maya Alsuos update 10.ipynb).
Run the notebook in Colab, copy the API public HTTPS URL, and use the settings icon.
The phone sends a sampled frame with general and fresh campus detections to /estimate-depth.
Near (<1.5 m), Medium (1.5–2.5 m), Far (>2.5 m) are displayed on matching boxes.
The handrail and currency overlays do not request distance. Object detection works offline.

## Build and test

Run flutter pub get, flutter analyze, flutter test and flutter run --release on Android.
The Android package ID and minSdk 28 are retained. The ML Kit dependency and ProGuard rules
support room-number OCR. Physical-device checks are required for recognition, camera,
distance estimates and key handling. Do not rely on this prototype for safe navigation.
