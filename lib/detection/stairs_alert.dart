import 'yolo_detector.dart';

/// Campus9 supplies stairs detections; no separate stairs model is loaded.
class StairsAlert {
  final Duration memory;
  final List<bool> _history = [];
  DateTime? _lastConfirmed;
  bool _announced = false;
  StairsAlert({this.memory = const Duration(seconds: 4)});
  bool get active => _announced;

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
        case 'left': return 'Stairs on your left';
        case 'right': return 'Stairs on your right';
        default: return 'Stairs ahead';
      }
    }
    final last = _lastConfirmed;
    if (_announced && last != null && now.difference(last) > memory) {
      _announced = false;
    }
    return null;
  }
}
