import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:tflite_flutter/tflite_flutter.dart';

/// One detected object. The box is normalized (0..1) in the upright
/// (portrait) camera image.
class Detection {
  final int classId;
  final String label;
  final double score;
  final double left, top, right, bottom;

  /// true = obstacle (warned while walking); false = info object (said on request)
  final bool isObstacle;

  Detection({
    required this.classId,
    required this.label,
    required this.score,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.isObstacle,
  });

  double get centerX => (left + right) / 2;
  double get width => right - left;
  double get height => bottom - top;

  /// Simple three-zone direction from the box center.
  String get direction {
    if (centerX < 1 / 3) return 'left';
    if (centerX > 2 / 3) return 'right';
    return 'ahead';
  }
}

/// Runs the YOLO model (assets/yolo11n.tflite, input [1, 3, 320, 320],
/// output [1, 84, 2100]) on live camera frames.
class YoloDetector {
  /// Square crop instead of squeezing (added). The camera image is tall (e.g. 720 x 1280);
  /// squeezing it into a square made every object half as tall (round coins became ovals,
  /// far objects too thin to detect). Now a square with the full width is cut out,
  /// [cropY] says where: 0 = top, 0.5 = middle, 1 = bottom. Boxes are given back in
  /// full-image coordinates (0..1), so the rest of the app is unchanged.
  /// Set useSquareCrop = false to go back to the old squeeze.
  static const bool useSquareCrop = true;
  static const double _pad = 114 / 255; // grey bars, as in YOLO training
  double _cropX0 = 0, _cropY0 = 0, _cropW = 1, _cropH = 1;

  // OBSTACLES – warned about while the user walks:
  // person, bicycle, car, bus, truck, bench, backpack,
  // chair, couch, potted plant, dining table (spoken as "table")
  // (motorcycle 3 and suitcase 28 removed Dec 28: both were said on office chairs; rare on campus)
  // (handbag 26 moved to the information objects Dec 28: usually on a desk or a chair, so it should not
  //  vibrate; a backpack stays an obstacle because it is often on the floor)
  static const Set<int> obstacleClasses = {
    0, 1, 2, 5, 7, 13, 24, 56, 57, 58, 60
  };

  // INFO OBJECTS – said only when the user asks "what's in front of me?":
  // handbag (Dec 28), bottle, cup, tv (spoken as "screen"), laptop, mouse,
  // (toilet 61 removed Dec 28: said at 0.81 on a white table next to a laptop; not needed on campus)
  // keyboard, cell phone, sink, clock
  // (microwave 68 removed: on campus it was a first-aid box on the wall)
  // (refrigerator 72 removed Dec 21: it was said on the elevator door at 90%)
  // (book 73 removed Dec 23: a banknote in the hand was called "book")
  static const Set<int> infoClasses = {
    26, 39, 41, 62, 63, 64, 66, 67, 71, 74
  };

  final double confThreshold;
  final double iouThreshold;

  late Interpreter _interpreter;
  late List<String> _labels;
  late int _inputSize;
  late bool _inputChannelsFirst; // [1, 3, H, W] vs [1, H, W, 3]
  late bool _outputChannelsFirst; // [1, 84, N] vs [1, N, 84]
  late int _numChannels;
  late int _numBoxes;
  late List<int> _classesToCheck;
  late Float32List _input;
  late Float32List _output;

  final double cropY;

  /// true = the whole picture with grey bars at the sides (nothing cut off).
  final bool fitWhole;

  YoloDetector({this.confThreshold = 0.4, this.iouThreshold = 0.45, this.cropY = 0.6, this.fitWhole = false});

  Future<void> load() async {
    final options = InterpreterOptions()..threads = 4;
    _interpreter =
        await Interpreter.fromAsset('assets/yolo11n.tflite', options: options);

    final labelsText = await rootBundle.loadString('assets/labels.txt');
    _labels = labelsText
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    final inShape = _interpreter.getInputTensor(0).shape;
    _inputChannelsFirst = inShape[1] == 3;
    _inputSize = _inputChannelsFirst ? inShape[2] : inShape[1];

    final outShape = _interpreter.getOutputTensor(0).shape;
    _outputChannelsFirst = outShape[1] < outShape[2];
    _numChannels = _outputChannelsFirst ? outShape[1] : outShape[2];
    _numBoxes = _outputChannelsFirst ? outShape[2] : outShape[1];

    _classesToCheck = {...obstacleClasses, ...infoClasses}
        .where((c) => c < _numChannels - 4)
        .toList();

    _input = Float32List(_inputSize * _inputSize * 3);
    _output = Float32List(_numChannels * _numBoxes);
  }

  /// Detects objects in one camera frame.
  /// [rotation] is the camera sensor orientation (usually 90 on Android phones).
  List<Detection> detect(CameraImage image, int rotation) {
    _fillInput(image, rotation);
    _interpreter.run(_input.buffer, _output.buffer);
    return _nonMaxSuppression(_readCandidates()).map(_toFullImage).toList();
  }

  // ---------- 1. Camera frame (YUV) -> model input ----------
  // Only the 320 x 320 pixels the model needs are converted, which keeps it fast.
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

    // square crop (side = shorter side), whole picture with grey bars (side = longer side,
    // fitWhole), or the old squeeze
    final short = uprightW < uprightH ? uprightW : uprightH;
    final long = uprightW < uprightH ? uprightH : uprightW;
    final side = fitWhole ? long : short;
    final cropWpx = useSquareCrop ? side : uprightW;
    final cropHpx = useSquareCrop ? side : uprightH;
    final x0 = ((uprightW - cropWpx) * 0.5).round();
    final y0 = ((uprightH - cropHpx) * cropY).round();
    _cropX0 = x0 / uprightW;
    _cropY0 = y0 / uprightH;
    _cropW = cropWpx / uprightW;
    _cropH = cropHpx / uprightH;

    for (int j = 0; j < s; j++) {
      final uy = y0 + (j * cropHpx) ~/ s;
      for (int i = 0; i < s; i++) {
        final ux = x0 + (i * cropWpx) ~/ s;
        if (ux < 0 || ux >= uprightW || uy < 0 || uy >= uprightH) {
          // outside the picture (fitWhole): grey, like the bars used in training
          final idx = j * s + i;
          if (_inputChannelsFirst) {
            _input[idx] = _pad;
            _input[area + idx] = _pad;
            _input[2 * area + idx] = _pad;
          } else {
            _input[idx * 3] = _pad;
            _input[idx * 3 + 1] = _pad;
            _input[idx * 3 + 2] = _pad;
          }
          continue;
        }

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

  /// Crop coordinates (0..1) -> full upright image coordinates (0..1).
  Detection _toFullImage(Detection d) => Detection(
        classId: d.classId,
        label: d.label,
        score: d.score,
        left: _cropX0 + d.left * _cropW,
        top: _cropY0 + d.top * _cropH,
        right: _cropX0 + d.right * _cropW,
        bottom: _cropY0 + d.bottom * _cropH,
        isObstacle: d.isObstacle,
      );

  static double _clamp(double x) => x < 0 ? 0 : (x > 255 ? 255 : x);

  // ---------- 2. Model output -> candidate boxes ----------
  double _value(int channel, int box) => _outputChannelsFirst
      ? _output[channel * _numBoxes + box]
      : _output[box * _numChannels + channel];

  List<Detection> _readCandidates() {
    final candidates = <Detection>[];
    for (int i = 0; i < _numBoxes; i++) {
      int bestClass = -1;
      double bestScore = confThreshold;
      for (final c in _classesToCheck) {
        final s = _value(4 + c, i);
        if (s > bestScore) {
          bestScore = s;
          bestClass = c;
        }
      }
      if (bestClass < 0) continue;

      double cx = _value(0, i), cy = _value(1, i);
      double bw = _value(2, i), bh = _value(3, i);
      // Boxes are usually normalized; if they come in pixels, normalize them.
      if (cx > 1.5 || cy > 1.5 || bw > 1.5 || bh > 1.5) {
        cx /= _inputSize;
        cy /= _inputSize;
        bw /= _inputSize;
        bh /= _inputSize;
      }
      candidates.add(Detection(
        classId: bestClass,
        label: bestClass < _labels.length ? _labels[bestClass] : 'object',
        score: bestScore,
        left: cx - bw / 2,
        top: cy - bh / 2,
        right: cx + bw / 2,
        bottom: cy + bh / 2,
        isObstacle: obstacleClasses.contains(bestClass),
      ));
    }
    return candidates;
  }

  // ---------- 3. Remove duplicate boxes (NMS) ----------
  List<Detection> _nonMaxSuppression(List<Detection> detections) {
    final remaining = [...detections]..sort((a, b) => b.score.compareTo(a.score));
    final kept = <Detection>[];
    while (remaining.isNotEmpty) {
      final best = remaining.removeAt(0);
      kept.add(best);
      remaining.removeWhere(
          (d) => d.classId == best.classId && _iou(d, best) > iouThreshold);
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

  void close() => _interpreter.close();
}
