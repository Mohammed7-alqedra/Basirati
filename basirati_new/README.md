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
       - assets/campus9_float32.tflite
       - assets/campus9_labels.txt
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
       - assets/campus9_float32.tflite
       - assets/campus9_labels.txt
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
  score 0.7 or more AND the same value in 2 of the last 3 frames (money model v3; see main.dart).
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
