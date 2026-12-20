# Basirati AI

Basirati is an Android assistive-vision graduation project designed to help people with visual impairments identify objects and campus facilities through a phone camera and spoken feedback. The Flutter application opens the camera automatically and performs object detection on the device.

## Current development status

The active detection implementation is the updated Campus13 package, introduced in commit `b4464fe`. It replaces the previous Campus9 implementation rather than combining the two. The current application is configured for independent YOLO testing: it does not connect to Render or upload camera frames for distance estimation. The separate Maya Update 14 distance backend and Flutter depth client are retained for later integration.

Static analysis passed and all six automated tests passed after the replacement. Physical-device recognition, release-build behavior, distance accuracy and end-to-end integration still require validation.

## Features

- Live camera object detection with bounding boxes for team testing.
- General object recognition and campus-specific recognition.
- Stair detection and spoken ascending/descending direction when sufficiently confident.
- Handrail detection, including early warnings when stairs may be nearby.
- Empty-chair search using chair and person bounding-box overlap.
- Jordanian banknote and coin recognition, individual values and total amounts in dinars and piasters. Ambiguous coin values are not guessed.
- Four-digit room-number recognition using on-device ML Kit OCR.
- Spoken object descriptions grouped by name and direction.
- Short detection memory to reduce flickering, overlapping-label filtering and priority speech for stairs and handrail alerts.

## AI models

All five TensorFlow Lite models and their corresponding label files are bundled in `assets/`.

| Model | Labels | Purpose |
| --- | --- | --- |
| `yolo11n.tflite` | `labels.txt` | General COCO object detection |
| `campus13_float32.tflite` | `campus13_labels.txt` | 13 campus classes |
| `helper_float32.tflite` | `helper_labels.txt` | Handrail recognition |
| `currency_float32.tflite` | `currency_labels.txt` | Jordanian currency recognition |
| `stairsdir_float32.tflite` | `stairsdir_labels.txt` | Stair direction recognition |

Campus13 classes: stairs, trash bin, door, fire extinguisher, bookshelf, wet floor sign, elevator, traffic cone, bollard, student chair, window, board and bench. The last four are additions relative to Campus9.

The detection pipeline uses repeated observations for stair direction and currency recognition, rather than announcing every individual prediction. General object detections are retained briefly (1.5 seconds) to reduce flickering. Campus-specific labels take priority over conflicting general labels.

## Phone controls

| Button | Action |
| --- | --- |
| Volume Up — short press | Read room number |
| Volume Up — double press | Find an empty chair |
| Volume Up — long press (600 ms) | Describe visible objects and their directions |
| Volume Down — short press | Identify currency pieces |
| Volume Down — double press | Announce total currency value |

Double presses use a 400 ms window. Android forwards these events to Flutter through the `basirati/keys` method channel. Volume keys are consumed by the application while it is open. Safety-related speech takes priority over ordinary descriptions.

## Project structure

```text
lib/
  main.dart                    Camera, detection coordination, speech and controls
  detection/
    yolo_detector.dart         General object detector
    campus_detector.dart       Custom model inference
    stairs_detector.dart       Stair-related detector and alert definitions
  ocr/
    room_reader.dart           Room-number recognition
  ui/
    overlay_painter.dart       Detection visualization
  depth/
    colab_depth_client.dart    Retained HTTP depth client and result parsing
    frame_encoder.dart         Retained camera frame encoding
assets/                        Five TFLite models and matching labels
android/                       Native Android configuration and volume-key handling
render_backend/                Standalone Python distance-estimation service
render_gateway/                Legacy Colab gateway (not required by standalone service)
test/                          Flutter unit and widget tests
pubspec.yaml                   Dependencies and asset registration
```

## Technology stack

- Flutter and Dart (SDK constraint `^3.13.7`), Android package `com.baseerte.baseerte_ai`.
- `camera` for live camera frames; `tflite_flutter` for local inference.
- `flutter_tts` for speech, `wakelock_plus` to keep the screen awake.
- `google_mlkit_text_recognition` for Latin-script OCR.
- `http` and `image` for the retained depth integration.
- Python, FastAPI, Docker and ONNX Runtime for the standalone distance backend.

## Distance estimation — separate backend

The standalone Render service uses Maya Update 14 distance logic with Depth Anything V2 Metric Hypersim Small, exported to ONNX for CPU inference. The calibration factor is 0.5087. The backend is designed to receive a camera image and normalized object bounding boxes and return JSON distance estimates, proximity levels and danger tiers.

Service URL: https://basirati-depth-test.onrender.com

- `GET /health`: service health.
- `POST /estimate-depth`: multipart image and detections, with environment selection.
- `/docs`: interactive API documentation.

The backend is deployed separately from the APK using the `render_backend/` Docker configuration. Colab is not required for the standalone service. The current fixed model input is 462 × 266 for the supported 9:16 portrait preprocessing path. The free Render instance may sleep and experience cold starts.

Automatic connection and reconnection were implemented in the earlier Flutter integration, but the new YOLO-only application does not currently invoke that integration. Reconnecting it requires adapting the retained client and distance display to the new application. The legacy gateway remains in the repository for historical compatibility.

## Build and test

Install Flutter and the Android SDK, clone the repository, and run:

```sh
flutter pub get
flutter analyze
flutter test
flutter run --release
```

Connect an Android phone with USB debugging enabled for physical-device testing. Grant camera permission when prompted. The current YOLO-only test does not require Colab or Render.

Test object recognition, campus classes, stair and handrail alerts, room OCR, empty-chair search, currency recognition, speech priority and volume controls independently. Then validate the distance backend and reconnect it in a separate integration step.

## Known limitations

- This is a research prototype, not a validated navigation or safety system. Do not rely on it as the sole means of avoiding obstacles or stairs.
- Physical-device testing and recognition accuracy validation remain necessary.
- The supplied stairs detector contains a reference to `assets/stairs_float32.tflite`, which is not bundled. The active application uses Campus13 and the stair-direction model; the unused/legacy reference requires review.
- The standalone depth backend is experimental, with free-tier resource limits and a shared tracker; it is not a production multi-user service.
- Some legacy internal names and comments still refer to Colab or Campus9. They do not describe the active model configuration.
