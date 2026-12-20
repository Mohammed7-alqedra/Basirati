import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:vibration/vibration.dart';

/// Danger-zone vibration (Nawal).
/// The server decides when there is danger: should_vibrate = the object was seen
/// in 2 of the last 3 replies AND it is "critical" (indoor: 1.5 m or closer).
/// The app vibrates only for obstacles (see colab_depth_client.dart), plays the
/// pattern and stops it from buzzing on every reply.
class VibrationManager {
  // These will come from the helper settings screen later.
  bool enabled = true;
  int strength = 255; // 1 (weak) .. 255 (strong), used only if the phone supports it

  /// While the danger stays, vibrate again at most every 3 seconds.
  static const repeatEvery = Duration(seconds: 3);

  /// wait, vibrate, wait, vibrate, wait, vibrate (ms) = 3 short pulses, 800 ms in total.
  static const List<int> _pattern = [0, 200, 100, 200, 100, 200];

  bool _hasVibrator = false;
  bool _hasAmplitude = false;
  bool _inDanger = false;
  DateTime _lastBuzz = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void>? _initDone;

  /// Call once when the app starts. Safe to call again: the phone is checked only once,
  /// and _buzz() / _cancel() wait for this check, so the first warning is never lost.
  Future<void> init() => _initDone ??= _checkPhone();

  Future<void> _checkPhone() async {
    try {
      _hasVibrator = (await Vibration.hasVibrator()) == true;
      _hasAmplitude = (await Vibration.hasAmplitudeControl()) == true;
    } catch (e) {
      debugPrint('Vibration not available: $e');
      _hasVibrator = false;
    }
  }

  /// Call after every server reply that the app uses.
  void onServerReply(bool shouldVibrate) {
    if (!shouldVibrate) {
      // Danger is over: stop any vibration still playing,
      // and the next danger vibrates at once.
      if (_inDanger) unawaited(_cancel());
      _inDanger = false;
      return;
    }
    final now = DateTime.now();
    final justEntered = !_inDanger;
    _inDanger = true;
    if (justEntered || now.difference(_lastBuzz) >= repeatEvery) {
      _lastBuzz = now;
      unawaited(_buzz());
    }
  }

  /// One short pulse: played when the app connects to Render, so you can feel
  /// that vibration works on this phone (test).
  Future<void> testPulse() async {
    await init();
    if (!enabled || !_hasVibrator) return;
    try {
      await Vibration.vibrate(duration: 150);
    } catch (e) {
      debugPrint('Vibration test error: $e');
    }
  }

  /// Call when the server connection is lost or the screen closes.
  Future<void> reset() async {
    _inDanger = false;
    await _cancel();
  }

  /// Stops a vibration that is still playing. Errors are only logged.
  Future<void> _cancel() async {
    await init();
    if (!_hasVibrator) return;
    try {
      await Vibration.cancel();
    } catch (e) {
      debugPrint('Vibration cancel error: $e');
    }
  }

  Future<void> _buzz() async {
    await init();
    if (!enabled || !_hasVibrator) return;
    try {
      if (_hasAmplitude) {
        final s = strength < 1 ? 1 : (strength > 255 ? 255 : strength);
        // One intensity per pattern segment, 0 for the waits: on Android the plugin passes
        // both lists to VibrationEffect.createWaveform(), which needs them the same length.
        await Vibration.vibrate(pattern: _pattern, intensities: [0, s, 0, s, 0, s]);
      } else {
        await Vibration.vibrate(pattern: _pattern);
      }
    } catch (e) {
      debugPrint('Vibration error: $e');
    }
  }
}
