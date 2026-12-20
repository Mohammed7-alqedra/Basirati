import 'yolo_detector.dart';

/// Decides when to say "Stairs ahead".
/// - Speaks only when stairs were found in 2 of the last 3 stairs checks
///   (one wrong frame is not enough).
/// - Says it once, then stays quiet while the stairs are still around.
/// - After no stairs for [memory], the next stairs are announced again.
class StairsAlert {
  final Duration memory;
  final List<bool> _history = [];
  DateTime? _lastConfirmed;
  bool _announced = false;

  StairsAlert({this.memory = const Duration(seconds: 4)});

  /// true while stairs are confirmed or were confirmed less than [memory] ago.
  bool get active => _announced;

  /// Call after every stairs check. Returns a sentence to say, or null.
  String? update(List<Detection> stairs, DateTime now) {
    _history.add(stairs.isNotEmpty);
    if (_history.length > 3) _history.removeAt(0);
    final confirmed = _history.where((found) => found).length >= 2;

    if (confirmed) {
      _lastConfirmed = now;
      if (_announced) return null;
      _announced = true;
      if (stairs.isEmpty) return 'Stairs ahead';
      final best = stairs.reduce((a, b) => a.score >= b.score ? a : b);
      switch (best.direction) {
        case 'left':
          return 'Stairs on your left';
        case 'right':
          return 'Stairs on your right';
        default:
          return 'Stairs ahead';
      }
    }

    final last = _lastConfirmed;
    if (_announced && last != null && now.difference(last) > memory) {
      _announced = false;
    }
    return null;
  }
}
