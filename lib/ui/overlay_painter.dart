import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../detection/yolo_detector.dart';
import '../depth/colab_depth_client.dart';

/// PDF pages 7–8: display only nearby warnings and pending measurements.
/// Colab danger status, not a separate Flutter distance threshold, drives this view.
class OverlayPainter extends CustomPainter {
  OverlayPainter(this.detections, this.estimates, {this.showDistance = true});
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
        final status = reading.dangerTier!.toUpperCase();
        return 'Near - ${reading.meters.toStringAsFixed(2)} m - $status';
      case 'info':
        return null;
      default:
        return 'Measuring…';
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
      final distance = showDistance ? navigationLabel(estimate) : '';
      if (distance == null) continue;
      final color = !showDistance
          ? const Color(0xFF4ADE80)
          : estimate?.dangerTier == 'critical' || estimate?.dangerTier == 'warning'
              ? const Color(0xFFFF5252)
              : const Color(0xFFB0BEC5);
      canvas.drawRect(rect, boxPaint..color = color);
      final label = '${d.label} - $direction';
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
            TextSpan(text: showDistance ? '$label\n' : label),
            if (showDistance) TextSpan(text: distance, style: TextStyle(color: color, fontSize: distanceFontSize)),
          ],
        ),
        textDirection: TextDirection.ltr,
        maxLines: showDistance ? 2 : 1,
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
  bool shouldRepaint(covariant OverlayPainter oldDelegate) =>
      oldDelegate.detections != detections || oldDelegate.estimates != estimates || oldDelegate.showDistance != showDistance;
}
