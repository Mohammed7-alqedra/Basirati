import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:camera/camera.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

/// Reads a room number (e.g. "1305") with Google ML Kit Text Recognition.
/// Runs on the phone, no internet needed.
///
/// Step 1 (now): reads the whole camera picture.
/// Step 2 (later): our YOLO model finds the room sign first, and only the sign is read.
class RoomReader {
  final _recognizer = TextRecognizer(script: TextRecognitionScript.latin);

  /// Room numbers on our campus have 4 digits (1301, 1312 ...).
  /// The look-arounds stop it from taking 4 digits out of a longer number.
  static final roomPattern = RegExp(r'(?<!\d)\d{4}(?!\d)');

  /// OPTIONAL: the real room numbers of our building. Leave empty to turn this off.
  /// When filled, a number that is not in the list but differs from ONE room in only
  /// one digit is corrected to it (e.g. 1103 -> 1303 when 1103 does not exist).
  static const knownRooms = <String>[
    // Fill with ALL real room numbers of the building (every floor), e.g. '1301', '1302', ...
    // Empty = no correction. Never fill with one floor only: rooms on other floors would be
    // "corrected" to this floor by mistake.
  ];

  static String _correct(String n) {
    if (knownRooms.isEmpty || knownRooms.contains(n)) return n;
    final close = knownRooms.where((r) {
      var diff = 0;
      for (var i = 0; i < 4; i++) {
        if (r[i] != n[i]) diff++;
      }
      return diff == 1;
    }).toList();
    return close.length == 1 ? close.first : n; // only when there is exactly one good guess
  }

  /// Takes a full-resolution photo (small, far signs are read better than from the
  /// live stream). Returns the room number, or null when none is found.
  Future<String?> readFromPhoto(CameraController controller) async {
    final file = await controller.takePicture();
    try {
      return await _read(InputImage.fromFilePath(file.path));
    } finally {
      try {
        await File(file.path).delete();
      } catch (_) {}
    }
  }

  /// Backup: reads one frame of the live stream (lower resolution).
  /// Must be called inside the stream callback: the frame's bytes are copied here,
  /// because the camera reuses the buffer after the callback ends.
  Future<String?> readFromFrame(CameraImage image, int sensorOrientation) {
    final bytes = _toNv21(image);
    final input = InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: InputImageRotationValue.fromRawValue(sensorOrientation) ??
            InputImageRotation.rotation90deg,
        format: InputImageFormat.nv21,
        bytesPerRow: image.width,
      ),
    );
    return _read(input);
  }

  Future<String?> _read(InputImage input) async {
    final text = await _recognizer.processImage(input);
    // If several numbers are seen, take the biggest one on the picture (the closest sign).
    String? best;
    double bestArea = 0;
    for (final block in text.blocks) {
      for (final line in block.lines) {
        final cleaned = _fixDigits(line.text);
        for (final m in roomPattern.allMatches(cleaned)) {
          final Rect r = line.boundingBox;
          final area = r.width * r.height;
          if (best == null || area > bestArea) {
            best = m.group(0);
            bestArea = area;
          }
        }
      }
    }
    return best == null ? null : _correct(best);
  }

  /// Letters that OCR often reads instead of digits on signs.
  /// Only used inside a line that already has digits, so normal words are not changed.
  static String _fixDigits(String s) {
    if (!RegExp(r'\d').hasMatch(s)) return s;
    const map = {'O': '0', 'o': '0', 'I': '1', 'l': '1', '|': '1', 'S': '5', 'B': '8'};
    final out = StringBuffer();
    for (final ch in s.split('')) {
      out.write(map[ch] ?? ch);
    }
    // "13 05" -> "1305" (a space between two digits only)
    return out.toString().replaceAll(RegExp(r'(?<=\d) (?=\d)'), '');
  }

  /// YUV420 (3 planes) -> NV21 (Y, then V/U interleaved), the format ML Kit wants on Android.
  static Uint8List _toNv21(CameraImage image) {
    final w = image.width, h = image.height;
    final y = image.planes[0], u = image.planes[1], v = image.planes[2];
    final out = Uint8List(w * h + 2 * (w ~/ 2) * (h ~/ 2));
    var i = 0;
    for (var row = 0; row < h; row++) {
      final start = row * y.bytesPerRow;
      out.setRange(i, i + w, y.bytes, start);
      i += w;
    }
    final uvPixel = u.bytesPerPixel ?? 1;
    for (var row = 0; row < h ~/ 2; row++) {
      for (var col = 0; col < w ~/ 2; col++) {
        final vIdx = row * v.bytesPerRow + col * (v.bytesPerPixel ?? uvPixel);
        final uIdx = row * u.bytesPerRow + col * uvPixel;
        out[i++] = v.bytes[vIdx];
        out[i++] = u.bytes[uIdx];
      }
    }
    return out;
  }

  /// Says "1305" digit by digit, the way people say room numbers: "1 3 0 5".
  static String spoken(String number) => 'Room ${number.split('').join(' ')}';

  void close() => _recognizer.close();
}
