# ML Kit text recognition (room numbers): we use only the Latin model.
# Without these lines "flutter run --release" can stop with "Missing classes" for the other languages.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
