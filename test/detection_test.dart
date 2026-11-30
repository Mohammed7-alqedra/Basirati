import 'package:baseerte_ai/detection/yolo_detector.dart';
import 'package:baseerte_ai/depth/colab_depth_client.dart';
import 'package:baseerte_ai/ui/overlay_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Detection chair({double left = 0.1, double right = 0.4}) => Detection(
        classId: 56,
        label: 'chair',
        score: 0.9,
        left: left,
        top: 0.2,
        right: right,
        bottom: 0.7,
        isObstacle: true,
      );

  test('Uploaded YOLO detection retains direction and obstacle semantics', () {
    final c = chair();
    expect(c.label, 'chair');
    expect(c.direction, 'left');
    expect(c.isObstacle, isTrue);
    expect(YoloDetector.obstacleClasses.contains(56), isTrue);
  });

  test('Depth parses matching label and normalized box coordinates', () {
    final now = DateTime(2026, 11, 28);
    final results = parseDepthEstimates([
      {
        'label': 'chair',
        'left': 0.1,
        'top': 0.2,
        'right': 0.4,
        'bottom': 0.7,
        'calibrated_distance_m': 2.3,
      },
      {'label': 'bad', 'calibrated_distance_m': null},
    ], now);
    expect(results, hasLength(1));
    expect(estimateForObject(chair(), results, now)?.meters, 2.3);
    expect(
      estimateForObject(chair(left: 0.65, right: 0.95), results, now),
      isNull,
    );
    expect(
      estimateForObject(
          chair(), results, now.add(const Duration(seconds: 7))),
      isNull,
    );
  });

  test('Update 11 uses smoothed distance and proximity tier', () {
    final now = DateTime(2026, 11, 28);
    final values = parseDepthEstimates([
      {
        'label': 'chair', 'left': 0.1, 'top': 0.2,
        'right': 0.4, 'bottom': 0.7,
        'calibrated_distance_m': 2.8, 'smoothed_distance_m': 2.5,
        'danger_tier': 'warning', 'direction': 'center',
      },
      {
        'label': 'chair', 'left': 0.65, 'top': 0.2,
        'right': 0.95, 'bottom': 0.7,
        'calibrated_distance_m': 3.2, 'smoothed_distance_m': 3.1,
        'danger_tier': 'info', 'direction': 'right',
      },
    ], now);
    expect(values[0].meters, 2.5);
    expect(values[0].isNear, isTrue);
    expect(values[0].direction, 'ahead');
    expect(values[1].isNear, isFalse);
  });

  test('Update 12 preserves independent proximity and danger fields', () {
    final now = DateTime(2026, 11, 30);
    final values = parseDepthEstimates([
      {
        'label': 'car', 'left': 0.1, 'top': 0.2,
        'right': 0.4, 'bottom': 0.7,
        'calibrated_distance_m': 4.1, 'smoothed_distance_m': 3.8,
        'proximity_level': 'medium', 'danger_tier': 'critical',
        'direction': 'center',
      },
      {
        'label': 'chair', 'left': 0.1, 'top': 0.2,
        'right': 0.4, 'bottom': 0.7,
        'calibrated_distance_m': 2.8,
      },
    ], now);
    expect(values[0].meters, 3.8);
    expect(values[0].proximityLevel, 'medium');
    expect(values[0].dangerTier, 'critical');
    expect(values[0].direction, 'ahead');
    expect(values[1].proximityLevel, isNull);
    expect(values[1].dangerTier, isNull);
  });

  test('PDF navigation display follows Colab danger tier', () {
    final now = DateTime(2026, 11, 30);
    DepthEstimate estimate(String? tier, double meters, String? proximity) =>
        DepthEstimate(
          label: 'car', left: 0.1, top: 0.2, right: 0.4, bottom: 0.7,
          meters: meters, measuredAt: now, dangerTier: tier,
          proximityLevel: proximity,
        );
    expect(OverlayPainter.navigationLabel(estimate('critical', 3.8, 'medium')),
        'Near - 3.80 m - CRITICAL');
    expect(OverlayPainter.navigationLabel(estimate('warning', 1.9, 'medium')),
        'Near - 1.90 m - WARNING');
    expect(OverlayPainter.navigationLabel(estimate('info', 7.0, 'far')), isNull);
    expect(OverlayPainter.navigationLabel(estimate('unknown', 2.0, null)),
        'Measuring…');
    expect(OverlayPainter.navigationLabel(null), 'Measuring…');
  });

  testWidgets('Uploaded overlay painter works with phone detections',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomPaint(
          painter: OverlayPainter([chair()], const []),
          child: const SizedBox(width: 300, height: 400),
        ),
      ),
    ));
    expect(
      find.byWidgetPredicate((w) =>
          w is CustomPaint && w.painter is OverlayPainter),
      findsOneWidget,
    );
  });
}
