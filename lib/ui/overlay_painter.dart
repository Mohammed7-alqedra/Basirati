import 'dart:math' as math;
import '../depth/colab_depth_client.dart';
import 'package:flutter/material.dart';

import '../detection/yolo_detector.dart';

/// Draws detection boxes on top of the camera preview.
/// For team testing only: blind users rely on voice and vibration.
/// Yellow = obstacle, teal = info object.
class OverlayPainter extends CustomPainter {
  final List<Detection> detections;

  OverlayPainter(this.detections);

  static final _obstaclePaint = Paint()
    ..color = const Color(0xFFFFB547)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3;
  static final _infoPaint = Paint()
    ..color = const Color(0xFF4FD1C5)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3;
  static final _labelBackground = Paint()..color = const Color(0xCC0F1B3D);

  @override
  void paint(Canvas canvas, Size size) {
    for (final d in detections) {
      final rect = Rect.fromLTRB(
        d.left * size.width,
        d.top * size.height,
        d.right * size.width,
        d.bottom * size.height,
      );
      canvas.drawRect(rect, d.isObstacle ? _obstaclePaint : _infoPaint);

      final text = TextPainter(
        text: TextSpan(
          text: '${d.label} ${(d.score * 100).round()}% · ${d.direction}',
          style: const TextStyle(color: Colors.white, fontSize: 14),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final top = (rect.top - text.height - 6).clamp(0.0, size.height);
      canvas.drawRect(
        Rect.fromLTWH(rect.left, top, text.width + 10, text.height + 6),
        _labelBackground,
      );
      text.paint(canvas, Offset(rect.left + 5, top + 3));
    }
  }

  @override
  bool shouldRepaint(OverlayPainter oldDelegate) =>
      oldDelegate.detections != detections;
}

/// PDF pages 7–8: display only nearby warnings and pending measurements.
/// Colab danger status, not a separate Flutter distance threshold, drives this view.
class DepthOverlayPainter extends CustomPainter {
  DepthOverlayPainter(this.detections, this.estimates, {this.showDistance = true});
  final bool showDistance;

  final List<Detection> detections;
  final List<DepthEstimate> estimates;

  static final _labelBackground = Paint()..color = const Color(0xCC0F1B3D);

  /// Null means hide the navigation box. Missing or unknown status is
  /// never treated as a clear path.
  static String? navigationLabel(DepthEstimate? estimate) {
    switch (estimate?.dangerTier) {
      case 'critical':
      case 'warning':
        final reading = estimate!;
        // Dec 23: "warning" is 1.5 to 2 m now (the server may still send it up to 3 m)
        if (reading.dangerTier == 'warning' && reading.meters > 2.0) return null;
        final status = reading.dangerTier!.toUpperCase();
        return 'Near - ${reading.meters.toStringAsFixed(2)} m - $status';
      case 'info':
        return null;
      default:
        // Dec 22: no distance yet -> only the name (it said "Measuring…" on every box all the time)
        return '';
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final now = DateTime.now();
    final boxPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    for (final d in detections) {
      final rect = Rect.fromLTRB(
        d.left.clamp(0.0, 1.0) * size.width,
        d.top.clamp(0.0, 1.0) * size.height,
        d.right.clamp(0.0, 1.0) * size.width,
        d.bottom.clamp(0.0, 1.0) * size.height,
      );
      if (rect.isEmpty) {
        continue;
      }
      final estimate = showDistance ? estimateForObject(d, estimates, now) : null;
      final direction = estimate?.direction ?? d.direction;
      // Dec 28: red box + CRITICAL / WARNING only for obstacles (the ones that vibrate and are spoken).
      // Information objects (laptop, keyboard, screen...) keep a grey box: name, score, side and the
      // distance in grey ("0.67 m"), without CRITICAL / WARNING, because they never vibrate.
      // Dec 28: an obstacle further than 2 m stays on the screen too (grey box + grey distance) instead of
      // disappearing when its distance arrives. Only the screen changes: no speech, no vibration there.
      final danger = (showDistance && d.isObstacle) ? navigationLabel(estimate) : null;
      final isDanger = danger != null && danger.isNotEmpty; // CRITICAL, or WARNING up to 2 m
      final String distance = !showDistance
          ? ''
          : (danger != null && danger.isNotEmpty)
              ? danger
              : (estimate == null ? '' : '${estimate.meters.toStringAsFixed(2)} m');
      final color = !showDistance
          ? const Color(0xFF4ADE80)
          : isDanger
              ? const Color(0xFFFF5252)
              : const Color(0xFFB0BEC5);
      canvas.drawRect(rect, boxPaint..color = color);
      final label = '${d.label} ${(d.score * 100).round()}% - $direction'; // Dec 22: score back on the box
      // Fit the complete status on the second line instead of truncating it.
      final maxLabelWidth = math.max(1.0, size.width - 18);
      final distanceProbe = TextPainter(
        text: TextSpan(text: distance, style: const TextStyle(fontSize: 13)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final distanceFontSize = distanceProbe.width > maxLabelWidth
          ? 13.0 * maxLabelWidth / distanceProbe.width
          : 13.0;
      distanceProbe.dispose();
      final text = TextPainter(
        text: TextSpan(
          style: const TextStyle(color: Colors.white, fontSize: 13),
          children: [
            TextSpan(text: distance.isNotEmpty ? '$label\n' : label),
            if (distance.isNotEmpty) TextSpan(text: distance, style: TextStyle(color: color, fontSize: distanceFontSize)),
          ],
        ),
        textDirection: TextDirection.ltr,
        maxLines: distance.isNotEmpty ? 2 : 1,
        ellipsis: '…',
      )..layout(maxWidth: maxLabelWidth);
      final x = rect.left.clamp(0.0, math.max(0.0, size.width - text.width - 10)).toDouble();
      final top = (rect.top - text.height - 6)
          .clamp(0.0, math.max(0.0, size.height - text.height - 6))
          .toDouble();
      canvas.drawRect(
        Rect.fromLTWH(x, top, text.width + 10, text.height + 6),
        _labelBackground,
      );
      text.paint(canvas, Offset(x + 5, top + 3));
      text.dispose();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant DepthOverlayPainter oldDelegate) =>
      oldDelegate.detections != detections || oldDelegate.estimates != estimates || oldDelegate.showDistance != showDistance;
}
