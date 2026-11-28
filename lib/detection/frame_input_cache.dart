import 'dart:typed_data';
import 'package:camera/camera.dart';

/// Reuses converted pixels for models with the same input size and layout.
/// Buffers are retained, but conversion results are invalidated each frame.
class FrameInputCache {
  final Map<int, Float32List> _inputs = {};
  final Set<int> _converted = {};

  void beginFrame() => _converted.clear();

  Float32List inputFor(CameraImage image, int rotation, int size, bool channelsFirst) {
    final key = size * 2 + (channelsFirst ? 1 : 0);
    final output = _inputs.putIfAbsent(key, () => Float32List(size * size * 3));
    if (!_converted.contains(key)) {
      _fillInput(image, rotation, size, channelsFirst, output);
      _converted.add(key);
    }
    return output;
  }

  static void _fillInput(CameraImage img, int rotation, int size, bool channelsFirst, Float32List output) {
    final w = img.width, h = img.height;
    final yPlane = img.planes[0], uPlane = img.planes[1], vPlane = img.planes[2];
    final yRow = yPlane.bytesPerRow;
    final uRow = uPlane.bytesPerRow, vRow = vPlane.bytesPerRow;
    final uPix = uPlane.bytesPerPixel ?? 1, vPix = vPlane.bytesPerPixel ?? 1;
    final yBytes = yPlane.bytes, uBytes = uPlane.bytes, vBytes = vPlane.bytes;

    final rotated = rotation == 90 || rotation == 270;
    final uprightW = rotated ? h : w;
    final uprightH = rotated ? w : h;
    final s = size;
    final area = s * s;

    for (int j = 0; j < s; j++) {
      final uy = (j * uprightH) ~/ s;
      for (int i = 0; i < s; i++) {
        final ux = (i * uprightW) ~/ s;

        // Map the upright pixel back to the sensor image.
        int sx, sy;
        switch (rotation) {
          case 90:
            sx = uy;
            sy = h - 1 - ux;
            break;
          case 180:
            sx = w - 1 - ux;
            sy = h - 1 - uy;
            break;
          case 270:
            sx = w - 1 - uy;
            sy = ux;
            break;
          default:
            sx = ux;
            sy = uy;
        }

        final y = yBytes[sy * yRow + sx];
        final u = uBytes[(sy >> 1) * uRow + (sx >> 1) * uPix] - 128;
        final v = vBytes[(sy >> 1) * vRow + (sx >> 1) * vPix] - 128;

        final r = _clamp(y + 1.402 * v) / 255.0;
        final g = _clamp(y - 0.344136 * u - 0.714136 * v) / 255.0;
        final b = _clamp(y + 1.772 * u) / 255.0;

        final idx = j * s + i;
        if (channelsFirst) {
          // Planar: all red, then all green, then all blue.
          output[idx] = r;
          output[area + idx] = g;
          output[2 * area + idx] = b;
        } else {
          final k = idx * 3;
          output[k] = r;
          output[k + 1] = g;
          output[k + 2] = b;
        }
      }
    }
  }

  static double _clamp(double x) => x < 0 ? 0 : (x > 255 ? 255 : x);

}
