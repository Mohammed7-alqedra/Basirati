import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;
import 'package:camera/camera.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

class RoomReader {
  final _recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  static final roomPattern = RegExp(r'(?<!\d)\d{4}(?!\d)');

  Future<String?> readFromPhoto(CameraController controller) async {
    final file = await controller.takePicture();
    try {
      return await _read(InputImage.fromFilePath(file.path));
    } finally {
      try { await File(file.path).delete(); } catch (_) {}
    }
  }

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
    return best;
  }

  static String _fixDigits(String s) {
    if (!RegExp(r'\d').hasMatch(s)) return s;
    const map = {'O': '0', 'o': '0', 'I': '1', 'l': '1', '|': '1', 'S': '5', 'B': '8'};
    final out = StringBuffer();
    for (final ch in s.split('')) { out.write(map[ch] ?? ch); }
    return out.toString().replaceAll(RegExp(r'(?<=\d) (?=\d)'), '');
  }

  static Uint8List _toNv21(CameraImage image) {
    final w = image.width, h = image.height;
    final y = image.planes[0], u = image.planes[1], v = image.planes[2];
    final out = Uint8List(w * h + 2 * (w ~/ 2) * (h ~/ 2));
    var i = 0;
    for (var row = 0; row < h; row++) {
      out.setRange(i, i + w, y.bytes, row * y.bytesPerRow);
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
  static String spoken(String number) => 'Room ${number.split('').join(' ')}';
  void close() => _recognizer.close();
}
