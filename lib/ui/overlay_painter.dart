import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../detection/yolo_detector.dart';
import '../depth/colab_depth_client.dart';

/// Show proximity and danger tier for fresh, matched Colab estimates.
class OverlayPainter extends CustomPainter {
  OverlayPainter(this.detections, this.estimates);

  final List<Detection> detections;
  final List<DepthEstimate> estimates;

  static final _labelBackground = Paint()..color = const Color(0xCC0F1B3D);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final now = DateTime.now();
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
      final estimate = estimateForObject(d, estimates, now);
      final direction = estimate?.direction ?? d.direction;
      // Prefer the server's tier; use the same thresholds for older responses.
      final tier = estimate == null
          ? null
          : switch (estimate.dangerTier?.trim().toLowerCase()) {
              'critical' => 'critical',
              'warning' => 'warning',
              'info' => 'info',
              _ => estimate.meters <= (direction == 'ahead' ? 1.5 : 1.2)
                  ? 'critical'
                  : estimate.meters <= 2.5 ? 'warning' : 'info',
            };
      final color = switch (tier) {
        'critical' => const Color(0xFFFF5252),
        'warning' => const Color(0xFFFFD54F),
        'info' => const Color(0xFF4ADE80),
        _ => const Color(0xFFB0BEC5),
      };
      canvas.drawRect(rect, Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3);
      final classification = switch (tier) {
        'critical' => 'Near (Critical)',
        'warning' => 'Near (Warning)',
        'info' => 'Far',
        _ => 'Measuring…',
      };
      final distance = estimate == null
          ? classification
          : '$classification - ${estimate.meters.toStringAsFixed(2)} m';
      final label = '${d.label} - $direction';
      final text = TextPainter(
        text: TextSpan(
          style: const TextStyle(color: Colors.white, fontSize: 13),
          children: [
            TextSpan(text: '$label\n'),
            TextSpan(text: distance, style: TextStyle(color: color)),
          ],
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: math.max(50.0, size.width - 18));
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
      oldDelegate.detections != detections || oldDelegate.estimates != estimates;
}
