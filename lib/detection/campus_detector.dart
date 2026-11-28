import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:tflite_flutter/tflite_flutter.dart';
import 'yolo_detector.dart';

/// Runs the supplied campus9, helper and currency YOLO11 models.
class CampusDetector {
  final String modelPath, labelsPath;
  final double confThreshold, iouThreshold;
  final Set<String> ignoredLabels, onlyLabels, obstacleLabels;
  Interpreter? _interpreter;
  List<String> _labels = [];
  late int _inputSize, _numChannels, _numBoxes;
  late bool _inputChannelsFirst, _outputChannelsFirst;
  late Float32List _input, _output;

  CampusDetector({
    required this.modelPath,
    required this.labelsPath,
    this.confThreshold = 0.4,
    this.iouThreshold = 0.45,
    this.ignoredLabels = const <String>{},
    this.onlyLabels = const <String>{},
    this.obstacleLabels = const <String>{},
  });

  Future<void> load() async {
    final labelsText = await rootBundle.loadString(labelsPath);
    final labels = labelsText.split('\n').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    final interpreter = await Interpreter.fromAsset(modelPath, options: InterpreterOptions()..threads = 4);
    final inShape = interpreter.getInputTensor(0).shape;
    _inputChannelsFirst = inShape[1] == 3;
    _inputSize = _inputChannelsFirst ? inShape[2] : inShape[1];
    final outShape = interpreter.getOutputTensor(0).shape;
    _outputChannelsFirst = outShape[1] < outShape[2];
    _numChannels = _outputChannelsFirst ? outShape[1] : outShape[2];
    _numBoxes = _outputChannelsFirst ? outShape[2] : outShape[1];
    if (_numChannels != 4 + labels.length) {
      interpreter.close();
      throw StateError('$modelPath has ${_numChannels - 4} classes, but $labelsPath has ${labels.length} names');
    }
    _labels = labels;
    _input = Float32List(_inputSize * _inputSize * 3);
    _output = Float32List(_numChannels * _numBoxes);
    _interpreter = interpreter;
  }

  bool get isLoaded => _interpreter != null;

  List<Detection> detect(CameraImage image, int rotation) {
    final interpreter = _interpreter;
    if (interpreter == null) return [];
    _fillInput(image, rotation);
    interpreter.run(_input.buffer, _output.buffer);
    return _nonMaxSuppression(_readCandidates());
  }

  void _fillInput(CameraImage img, int rotation) {
    final w = img.width, h = img.height;
    final yPlane = img.planes[0], uPlane = img.planes[1], vPlane = img.planes[2];
    final yRow = yPlane.bytesPerRow;
    final uRow = uPlane.bytesPerRow, vRow = vPlane.bytesPerRow;
    final uPix = uPlane.bytesPerPixel ?? 1, vPix = vPlane.bytesPerPixel ?? 1;
    final yBytes = yPlane.bytes, uBytes = uPlane.bytes, vBytes = vPlane.bytes;

    final rotated = rotation == 90 || rotation == 270;
    final uprightW = rotated ? h : w;
    final uprightH = rotated ? w : h;
    final s = _inputSize;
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
        if (_inputChannelsFirst) {
          // Planar: all red, then all green, then all blue.
          _input[idx] = r;
          _input[area + idx] = g;
          _input[2 * area + idx] = b;
        } else {
          final k = idx * 3;
          _input[k] = r;
          _input[k + 1] = g;
          _input[k + 2] = b;
        }
      }
    }
  }

  static double _clamp(double x) => x < 0 ? 0 : (x > 255 ? 255 : x);

  // ---------- 2. Model output -> candidate boxes ----------
  double _value(int channel, int box) => _outputChannelsFirst
      ? _output[channel * _numBoxes + box]
      : _output[box * _numChannels + channel];

  List<Detection> _readCandidates() {
    final candidates = <Detection>[];
    final numClasses = _numChannels - 4;
    for (int i = 0; i < _numBoxes; i++) {
      int best = 0;
      double score = _value(4, i);
      for (int c = 1; c < numClasses; c++) {
        final v = _value(4 + c, i);
        if (v > score) { score = v; best = c; }
      }
      if (score <= confThreshold || !score.isFinite) continue;
      final label = _labels[best];
      if (ignoredLabels.contains(label)) continue;
      if (onlyLabels.isNotEmpty && !onlyLabels.contains(label)) continue;
      double cx = _value(0, i), cy = _value(1, i);
      double bw = _value(2, i), bh = _value(3, i);
      if (![cx, cy, bw, bh].every((v) => v.isFinite) || bw <= 0 || bh <= 0) continue;
      if (cx > 1.5 || cy > 1.5 || bw > 1.5 || bh > 1.5) {
        cx /= _inputSize; cy /= _inputSize; bw /= _inputSize; bh /= _inputSize;
      }
      candidates.add(Detection(
        classId: best, label: label, score: score,
        left: cx - bw / 2, top: cy - bh / 2,
        right: cx + bw / 2, bottom: cy + bh / 2,
        isObstacle: obstacleLabels.contains(label),
      ));
    }
    return candidates;
  }

  List<Detection> _nonMaxSuppression(List<Detection> detections) {
    final remaining = [...detections]..sort((a, b) => b.score.compareTo(a.score));
    final kept = <Detection>[];
    while (remaining.isNotEmpty) {
      final best = remaining.removeAt(0);
      kept.add(best);
      remaining.removeWhere((d) => d.label == best.label && _iou(d, best) > iouThreshold);
    }
    return kept;
  }
  double _iou(Detection a, Detection b) {
    final left = a.left > b.left ? a.left : b.left;
    final top = a.top > b.top ? a.top : b.top;
    final right = a.right < b.right ? a.right : b.right;
    final bottom = a.bottom < b.bottom ? a.bottom : b.bottom;
    final iw = right - left, ih = bottom - top;
    final inter = (iw > 0 ? iw : 0) * (ih > 0 ? ih : 0);
    final union = a.width * a.height + b.width * b.height - inter;
    return union <= 0 ? 0 : inter / union;
  }

  void close() {
    _interpreter?.close();
    _interpreter = null;
  }
}
