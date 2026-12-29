Basirati – camera and object detection

The folders here match our project, so each file goes to the same place.

1. Copy lib into the project's lib folder (main.dart replaces the old one).
2. Copy assets to the project root, next to lib.
3. Replace android/app/src/main/kotlin/com/example/baseerte_ai/MainActivity.kt with the one here. Keep your own package line if it is different.
4. In the terminal, inside the project folder:
   flutter pub add camera tflite_flutter flutter_tts wakelock_plus
5. In pubspec.yaml, under flutter:
     assets:
       - assets/yolo11n.tflite
       - assets/labels.txt
6. In android/app/src/main/AndroidManifest.xml, above <application>:
   <uses-permission android:name="android.permission.CAMERA" />
7. In android/app/build.gradle, inside defaultConfig, set minSdk to 28.
8. Run on a real phone:
   flutter run --release

When the app opens it says "Started". Long-press Volume Up to hear what is in front of you.

Stairs model (added – nothing above changed)

New files:
  lib/detection/stairs_detector.dart   (stairs model + when to say "Stairs ahead")
  assets/stairs_float32.tflite
  assets/stairs_labels.txt
main.dart: only new lines were added (search for "stairs" / "Stairs").

1. Copy the new files to the same places, and replace main.dart.
2. In pubspec.yaml, add two lines under the assets you already have:
     assets:
       - assets/yolo11n.tflite
       - assets/labels.txt
       - assets/stairs_float32.tflite
       - assets/stairs_labels.txt
3. flutter run --release

How it works:
- The stairs model runs on every 3rd frame (stairs don't move), confidence 0.3.
- It speaks only when stairs are found in 2 of the last 3 checks:
  "Stairs ahead" / "Stairs on your left" / "Stairs on your right".
  It says it once, and again only after 4 seconds without stairs.
- Stairs boxes are drawn like obstacles (yellow, label "stairs").
- If the stairs model can't load or fails, only the stairs check turns off;
  the rest of the app keeps working (the reason is printed in the debug console).
- The ms on the top bar now includes the stairs model on every 3rd frame.

Volume Up long press (fixed)
- On some phones (e.g. Samsung) holding Volume Up gave the short-press message.
  MainActivity.kt now also measures how long the key was held: 0.6 s or more = long press.
  Replace MainActivity.kt with the one here (keep your own package line if it is different).

Campus model campus9 (replaces the stairs model)

The stairs-only model is replaced by our campus9 model. It finds the stairs AND 8 more objects:
trash bin, door, fire extinguisher, bookshelf, wet floor sign, elevator, traffic cone, bollard.

Changed / new files:
  lib/detection/campus_detector.dart   (new: runs campus9)
  lib/main.dart                        (uses campus9 instead of the stairs model; search for "campus")
  assets/campus9_float32.tflite        (new)
  assets/campus9_labels.txt            (new: 9 names, never change their order)
  assets/stairs_float32.tflite, assets/stairs_labels.txt  -> removed
  lib/detection/stairs_detector.dart   stays: its StairsAlert decides when to say "Stairs ahead"

1. Copy lib and assets to the same places (main.dart replaces the old one).
2. Delete assets/stairs_float32.tflite and assets/stairs_labels.txt from the project.
3. In pubspec.yaml, the assets list becomes (the two stairs lines are replaced):
     assets:
       - assets/yolo11n.tflite
       - assets/labels.txt
       - assets/campus13_float32.tflite
       - assets/campus13_labels.txt
4. flutter run --release

How it works now:
- campus9 runs on every 3rd frame, confidence 0.4 (91% of stairs found, 0% false alarms on test photos).
- Stairs warnings are the same as before: 2 of the last 3 checks, said once, again after 4 s without stairs.
- The other 8 objects are drawn on screen and said on a long press of Volume Up
  ("door ahead, trash bin on your left"). They are not spoken automatically yet.
- If campus9 can't load or fails, only this check turns off; the COCO model keeps working.

Handrail + room number (added – nothing above changed)

New files:
  lib/ocr/room_reader.dart           (reads the 4-digit room number with Google ML Kit)
  android/app/proguard-rules.pro     (needed for flutter run --release with ML Kit)
  assets/helper_float32.tflite       (helper model: room sign + handrail; only the handrail is used)
  assets/helper_labels.txt
main.dart: new lines only (search for "Handrail" / "Room number"), plus 2 changed lines:
  the stairs sentence can now end with the handrail, and the short press reads the room number.

1. Copy the new files to the same places, and replace main.dart.
   If you already have android/app/proguard-rules.pro, add our 4 lines to the end of yours.
2. In the terminal, inside the project folder:
     flutter pub add google_mlkit_text_recognition
3. In pubspec.yaml, the assets list becomes:
     assets:
       - assets/yolo11n.tflite
       - assets/labels.txt
       - assets/campus13_float32.tflite
       - assets/campus13_labels.txt
       - assets/helper_float32.tflite
       - assets/helper_labels.txt
4. flutter run --release

How it works:
- Handrail: only while stairs are around, the helper model looks for the handrail (at most once a second)
  and says it once: "Stairs ahead, handrail on your right" (or later "Handrail on your left").
- Room number: short press of Volume Up -> "Reading room number" -> a full photo is read ->
  "Room 1 3 0 5", or "No room number found. Step back and face the sign".
  Only 4 digits in a row count; if several numbers are seen, the biggest one is said.
  Signs are high, next to the top of the door: stand 2-3 m away, facing the door.
- Any error in these parts: only that part stops; the rest of the app keeps working.

Jordanian money (added – nothing above changed)

New files:
  assets/currency_float32.tflite     (money model: 5 notes + 4 coins)
  assets/currency_labels.txt         (9 names, never change their order)
Changed:
  MainActivity.kt: a new Volume Down block, one press / two presses (Volume Up is the same as before).
  main.dart: new lines only (search for "Money").

1. Copy the 2 new files to assets/, and replace main.dart and MainActivity.kt.
2. In pubspec.yaml add 2 lines to the assets list:
       - assets/currency_float32.tflite
       - assets/currency_labels.txt
3. flutter run --release

How it works:
- Volume Down ONCE  -> "Checking money" -> says each piece ("Ten dinars", or "3 pieces. 2 times Ten dinars, Half dinar").
- Volume Down TWICE quickly (within 0.4 s) -> "Checking money" -> says only the total ("Total 20 dinars and 50 piasters").
- Either way, the next 6 camera frames are checked.
- It says the value ("Ten dinars", "Half dinar", "Five piasters") only if it is sure:
  score 0.7 or more AND the same value in 2 of the last 3 frames (money model v4; see main.dart).
  It needs to see the same pieces in 2 of the last 3 frames, so keep the hand still.
- Otherwise: "Not sure. Show one note at a time, or spread the coins on your hand".
- Best: about 20-30 cm in front of the phone, on a plain background.
  Coins: spread on the open hand, not on top of each other.
  Notes: one at a time is the most reliable; notes held on top of each other (like a fan) are
  partly hidden and can be missed or counted wrong.
- Volume Down no longer changes the volume while the app is open (same as Volume Up).
- Any error in this part: only money reading stops; the rest of the app keeps working.

Fixes after the first phone test (added)

- COCO said "bench" for a handrail and "refrigerator" for a bookshelf:
  a COCO box on top of a campus9 / handrail box is now removed (our campus name wins);
  "bench" and "refrigerator" need score 0.7; "bench" is not said while stairs are around.
- Room number 1303 read as 1103: the camera was "medium" (the photo was small).
  It is now ResolutionPreset.high. If the app becomes slow on the phone, put medium back
  (one line in main.dart, search "ResolutionPreset").
- Optional: lib/ocr/room_reader.dart -> knownRooms. Write the real room numbers of the
  building there; a number one digit away from exactly one real room is corrected to it.

Empty chair (added, no new model – uses the COCO model that is already in the app)

Changed: MainActivity.kt (Volume Up two quick presses) and main.dart (search "Empty chair").
Nothing to add in pubspec.

- Volume Up TWICE quickly -> "Looking for an empty chair" -> the next 5 frames are checked.
- A chair (or couch) is "taken" when a person box covers 30% or more of it.
- "Empty chair on your left" / "3 empty chairs, the closest one ahead" (biggest box = closest)
  / "All chairs here are taken" / "No chairs seen. Turn slowly and try again".
- Because of the double press, a single short press (room number) now waits 0.4 s first.

All buttons now:
  Volume Up   long          -> describe objects
  Volume Up   once          -> room number
  Volume Up   twice         -> empty chair
  Volume Down once          -> money, each piece
  Volume Down twice         -> money, total only

Money model v2 (fine-tuned, 10 classes) – ready in the code
- The new model adds "small coin back" (the side that looks the same on 5 and 10 piasters).
- When it arrives, replace only assets/currency_float32.tflite and assets/currency_labels.txt (10 lines).
- It says: "Small coin, 5 or 10 piasters. Turn it over";
  total: "Total 1 dinar, plus one small coin face down. Turn them over".
- With the old 9-class model files nothing changes.

Handrail early warning (added – for stairs going DOWN)

The chest camera often cannot see stairs going down (the steps are below the floor edge),
but the handrail is high and visible. Changed: main.dart only (search "early warning").
- With no stairs seen, the helper model looks for a handrail once a second.
- Handrail with score 0.6+ in 2 of the last 3 checks ->
  "Careful, handrail on your right, stairs may be near. Tilt the phone down to check".
- Then 6 seconds to tilt the phone down: stairs found -> "Yes, stairs ahead";
  nothing found -> "No stairs seen. Still, walk carefully".
- Said once; said again only after no handrail for 8 seconds, and never right after real stairs.
- When stairs ARE seen, it works as before: "Stairs ahead, handrail on your right".
- Tip: tilt the phone holder down 20-30 degrees so the camera sees the floor 1-3 m ahead.
- Ramps and balcony rails also have handrails, so sometimes it warns with no stairs: that is
  why it says "may be near". If it warns too often, raise _railEarlyScore (0.6 -> 0.7).

Stairs direction (added – new model, campus9 not changed)

New files: assets/stairsdir_float32.tflite, assets/stairsdir_labels.txt ("stairs up", "stairs down").
pubspec.yaml: add these 2 lines to the assets list (10 asset lines in total now).
Changed: main.dart only (search "direction").
- Runs only when campus9 sees stairs, when a handrail is seen with no stairs, or during the tilt check.
- Says the direction only at score 0.5+ AND the same direction in 2 of the last 3 checks:
  "Stairs going up ahead" / "Stairs going down on your left"; otherwise "Stairs ahead" as before.
- Handrail with no stairs: first the direction model looks; if it sees stairs ->
  "Stairs going down ahead, handrail on your right" (no tilting needed).
  Only if it sees nothing -> "... Tilt the phone down to check" -> "Yes, stairs going down ahead"
  or "No stairs seen. Still, walk carefully".
- Test (40 university photos never used in training, score 0.5): up 14/19 right, down 9/21 right,
  0 wrong; the rest -> plain "Stairs ahead".
- If the model fails to load or errors, the app works exactly as before (no direction).

Speech priority (added)

Changed: main.dart only (search "Speech priority").
- Stairs / handrail messages are urgent: they stop any other speech at once.
- Nothing cuts an urgent message: a money value, room number, chair or description that comes
  meanwhile waits and is said right after it.
- If a normal message was cut by a warning, it is said again after the warning.
- Safety net: if the phone never reports the end of a warning, speech is unblocked after 8 s.

Fixes after the second phone test (added)

1. Square crop instead of squeeze (yolo_detector.dart, campus_detector.dart):
   the tall camera image (720 x 1280) was squeezed into a square, so objects were half as tall
   (coins became ovals, far objects too thin). Now a square with the full width is cut out
   (cropY 0.6 for COCO; 0.75 for campus9, handrail and stairs direction = more floor, less ceiling).
   Money uses fitWhole: the whole picture with grey bars, so money anywhere in the hand is kept.
   Boxes are mapped back to the full image, so drawing and left/ahead/right work as before.
   To go back: useSquareCrop = false in both files.
2. Short memory (main.dart, "Short memory"): an object stays seen for 1.5 seconds after its last
   detection, so far objects that are found in some images only do not flicker.
3. Microwave removed from the COCO classes: on campus it was a first-aid box on the wall.
4. Spoken names (assets/labels.txt only, no code change): "dining table" is now said "table",
   and "tv" is said "screen" (it also catches TV screens on classroom walls). The class numbers stay the same.
5. Real benches: a bench under a balcony railing was removed because its box sat inside the handrail box.
   Now a "bench" is removed by a handrail only when the two boxes are almost the same (IoU 0.5 or more,
   which means COCO called the handrail itself "bench"). A bench now needs a score of 0.5 (was 0.7: a real
   bench was often missed because its score goes up and down). No "bench" while a stairs warning is on.

Campus model campus13 (Dec 18) - replaces campus9
=================================================
Same file type and code as campus9; classes 0-8 have the same numbers. 4 new classes:
  student chair (info; also used by the empty-chair search), window (info), board (info), bench (obstacle).
Files:
  assets/campus13_float32.tflite   (new, replaces campus9_float32.tflite)
  assets/campus13_labels.txt       (new: 13 names, never change their order)
  lib/main.dart                    (_campus uses campus13; "bench" added to obstacles;
                                    _checkChair also counts "student chair" boxes)
In pubspec.yaml replace the two campus9 lines with:
       - assets/campus13_float32.tflite
       - assets/campus13_labels.txt
COCO is not changed. A COCO box on a campus13 box is removed (our name wins), so a classroom chair is
said "student chair", and our bench wins over COCO's bench. COCO's "bench" still works for other benches.
Results (our 46 test photos): student chair 92%, bench 4/4, stairs 100%; public photos: bookshelf 31% -> 97%.
Update (Dec 19): assets/campus13_float32.tflite is now campus13c (same file name, same labels, same code).
  campus13b = fine-tune with fixed labels (hand-drawn door boxes, no "window" on the first-aid box,
              no bench boxes on stair railings, stairs photos without a stairs box removed).
  campus13c = campus13b + hand-drawn stairs boxes on 28 of our stairs photos the old models missed.
  Test (47 own photos the model never saw, conf 0.4):
              stairs 17/17 (app-style square crop: 14/17, campus13b 12/17), student chair 12/13,
              bench 4/4, window 1/2 with 0 false alarms (the first-aid box is no longer "window").
  Known weak: the white door with the green frame (one place, 3 test photos: missed). The room-number
  reader still reads its sign. If it is missed often on the phone: ~20 photos of these doors + a short fine-tune.

Full version (Dec 20, 2026): what runs where
============================================
PHONE (offline, this Flutter project): all detection features above (COCO, campus13c, stairs direction, handrail,
money, room number, speech). They work with no internet.
  + connection to the Render server: lib/depth/colab_depth_client.dart, lib/depth/frame_encoder.dart,
    distance lines in lib/main.dart, DepthOverlayPainter in lib/ui/overlay_painter.dart (Mohammed's integration).
  + danger-zone vibration (Nawal): lib/feedback/vibration_manager.dart, shouldVibrate in colab_depth_client.dart,
    vibration: ^3.1.3 in pubspec.yaml, VIBRATE permission in AndroidManifest.xml.
  + the upload to Render happens on the frames where the campus model ran, so stairs, trash bins, cones,
    benches... get a distance and vibration too (not only COCO objects). At most one upload every 1.8 s.
RENDER (online, folder render_backend only): Maya's Update 16 server (distance with Depth Anything V2,
  direction, danger tier, tracking, should_vibrate). The depth model runs as ONNX (no PyTorch), Docker.
  Render settings: root directory render_backend, runtime Docker, health check /health.
The app uses https://basirati-depth-test.onrender.com (lib/main.dart, _renderUrl).
No internet or no server: distance and vibration stop, everything else keeps working; the app retries every 5 s.
After copying: flutter pub get, then a full flutter run --release (new package and new permission).

Money model v4 (Dec 21, 2026)
=============================
assets/currency_float32.tflite is now v4 (fine-tuned from v3 on new phone photos + v3's same public data).
Same 10 names, same order, same input [1,3,640,640] and output [1,14,8400], so no code changed.
Test photos never trained on (app rule, score 0.7): right 96/103, wrong 1 (v3: right 48, wrong 17).
5 dinars 24/24 (v3 2/24), 10 qirsh 25/25, 5 qirsh 19/24 with 0 wrong (5 'not sure').
Public photos: right 636/675 (v3 621), so the other notes were not forgotten.
To go back to v3: put v3's currency_float32.tflite back in assets (labels file is the same).

Changes on Dec 21, 2026 (after the campus test photos)
======================================================
- COCO refrigerator (72) is not checked any more: it was said on the elevator door at 90%.
- COCO toilet (61) stays, but needs a score of 0.7 (it was wrong at 0.41 on a trash bin and 0.49 on a window sill).
- campus13c "board" is not drawn or said any more (it was said on an empty wall).
- campus13c "traffic cone" and "bollard" are not drawn or said any more (not needed on campus).
- campus13c "student chair" is now an obstacle: said while walking and it vibrates when close, like a COCO chair.
- Nawal: warning beep with the danger-zone vibration (lib/feedback/vibration_manager.dart,
  assets/sounds/warning_beep.wav, audioplayers: ^6.8.1 in pubspec.yaml). See her README_sound.txt notes:
  media volume, no audio focus (never stops the speech), errors only logged.
- Money model v4 (see above).
COCO classes used now (25): obstacles 0 1 2 3 5 7 13 24 26 28 56 57 58 60; info 39 41 61 62 63 64 66 67 71 73 74.
After copying: flutter pub get, then a full flutter run --release (new package and new sound file).
- Screen: stairs always drawn + the 5 biggest (closest) other boxes. Distance, vibration and "what's in front" still use all.
- COCO "chair" on our "student chair" is removed (the chair was named twice).
- COCO "person" needs 0.5 (said on a computer case at 0.40).
- Short memory: the same name with centres closer than 10% of the picture is one object (a mouse was drawn 3 times).

Campus model campus14 (Dec 22, 2026)
====================================
assets/campus14_float32.tflite + assets/campus14_labels.txt replace campus13 (14 classes: the 13 of campus13 + table).
Fine-tuned from campus13c (its 13 outputs copied exactly) with: the doctors' desk (51 photos, boxes by hand),
windows (also with the blind down), the long stairs that were missed (26 photos), and 800 public elevator photos.
Test photos never trained on (conf 0.4):          campus13c   campus14
  stairs (app view, square crop 320)                17/25       23/25
  long stairs (app view)                             3/8         7/8
  window                                             3/14       12/14
  door                                               4/7         6/7   (white doors 019/021: 0.17/0.00 -> 0.89/0.75)
  table (doctors' desk, app view)                     -         10/11, false alarms 2/60
  public photos: no class worse (elevator 83/230 -> 220/230); tflite check PASS (0.0000).
In the app "table" is an obstacle; board, traffic cone and bollard are not used.
- Danger speech (Dec 22): when an obstacle is "critical" (vibration + beep), right after the beep the app says
  what it is, where and how far: "Chair ahead, 1 meter" / "Table on your left, 1.5 meters" / "Person ahead, less than 1 meter".
  Only the closest one; the same object (name + side) at most every 5 s; stairs are left out (own warning).
  Distance rounded to half a meter. Code: _sayDanger in lib/main.dart.
- Warning speech (Dec 22): 1.5-3 m ("warning") -> the same sentence, no vibration or beep, only when nothing else is
  being said, the same object at most every 10 s.
- Screen (Dec 22): no "Measuring…" any more. A box shows its distance only when Render has measured it; without a
  connection to Render the boxes show only the name. A distance now also matches a box that moved a little
  (same name, centres closer than 12% of the picture), because the reply is for a frame 1-3 s old.
- Screen (Dec 22): the score is back on every box ("chair 82% - ahead").

Changes on Dec 23, 2026
=======================
- Money mode: from the money key (Volume Down) until the answer has been said (+4 s), ONLY the money model runs.
  Any speech is cut, a room reading or empty-chair search still running is stopped, no distance / vibration /
  danger speech / stairs / room number, other keys are ignored. Safety limit: 15 s.
- "warning" is 1.5 to 2 m now (was 1.5 to 3): the app speaks it only up to 2 m and draws it only up to 2 m;
  render_backend/main.py indoor "medium" 3.0 -> 2.0 (redeploy on Render to use it there too).
- COCO "book" (73) removed: a banknote in the hand was called "book".
- Room mode (Dec 23): the same for the room number (Volume Up short): from the key until the number has been said
  (+4 s), only the room reader runs; speech is cut, no distance / vibration / danger speech / stairs; other keys
  are ignored, except the money keys (they stop the room reading). Safety limit: 20 s.
- The short test buzz when Render connects was removed (Dec 23).

Changes on Dec 27, 2026
=======================
- render_backend/main.py is now Maya's Update 16 notebook. The only change in the numbers: SCALE_FACTOR
  0.5087 -> 0.4682, so every distance is about 8% shorter than before (2.0 m is now 1.84 m).
  Indoor "medium" stays 2.0 (Dec 23 decision; her notebook has 3.0). REDEPLOY render_backend on Render to use it.

Changes on Dec 28, 2026
=======================
- The danger speech says the distance exactly as calculated, with 2 decimals like on the screen
  ("Chair ahead, 1.27 meters"). Before, it was rounded to half a metre. lib/main.dart: _distanceWords.
- toilet (COCO 61) removed: it was said at 0.81 on a white table next to a laptop, and it is not needed on
  campus (the door is found instead). COCO then used 23 classes. lib/detection/yolo_detector.dart: infoClasses.
- "wet floor sign" (campus14) needs a score of 0.75 (other campus classes 0.4): it was said on the yellow
  measuring tape and on blurry floor, and real signs are rare on campus. lib/main.dart: _campusStrict.
- motorcycle (COCO 3) and suitcase (COCO 28) removed: both were said on office chairs, and they are rare on
  campus. sink needs a score of 0.7 (lib/main.dart: _cocoStrict). COCO now uses 21 classes.
- campus "table" is removed when 70% or more of its box is inside a COCO chair or person box (it was said on
  the metal base of office chairs and on a jacket). A real lecturer's desk is wider, so it stays.
  lib/main.dart: _dropFalseTables, _insideOf.
- COCO "bench" is removed when 70% or more of its box is inside a chair or table box (it was said on an
  office chair and on a desk). lib/main.dart: _cleanCoco.
- "What is in front" (describe) also says the exact distance with 2 decimals (was "about 1.3 meters").
- Screen: the red box and "CRITICAL / WARNING" are shown only for obstacles (the objects that vibrate and are
  spoken). Information objects (laptop, keyboard, screen...) get a grey box with their distance in grey
  ("0.67 m"), without CRITICAL / WARNING. lib/ui/overlay_painter.dart.
- Screen: an obstacle further than 2 m no longer disappears when its distance arrives: it stays as a grey box
  with its distance in grey ("3.02 m"). Speech and vibration are unchanged (nothing is said beyond 2 m).
- Upload to Render every 1 s (was 1.8 s), still one at a time. lib/main.dart: _uploadEvery.
- The top bar shows the Render reply time (photo taken -> distances back) and its average:
  "Render connected · reply 1450 ms (avg 1320 ms)". lib/main.dart: _lastReplyMs.
- Less noise: vibration + beep + speech (critical) and the warning sentence (1.5-2 m) only for obstacles
  straight AHEAD (nothing for left / right; stairs keep their own warnings). The same object is announced
  again only when it came at least 30 cm closer; it is forgotten after 5 s without danger.
  lib/main.dart: _sayDanger, _isNewOrCloser. (Before: every 5 s / 10 s, and the vibration every 3 s.)
- handbag is now an information object (no vibration): it is usually on a desk or a chair.
  backpack stays an obstacle (often on the floor). lib/detection/yolo_detector.dart.
