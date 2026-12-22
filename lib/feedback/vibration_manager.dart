import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:vibration/vibration.dart';

/// Danger-zone vibration (Nawal).
/// The server decides when there is danger: should_vibrate = the object was seen
/// in 2 of the last 3 replies AND it is "critical" (indoor: 1.5 m or closer).
/// The app vibrates only for obstacles (see colab_depth_client.dart), plays the
/// pattern together with a soft warning beep, and stops it from buzzing on every reply.
class VibrationManager {
  // These will come from the helper settings screen later.
  bool enabled = true;
  int strength = 255; // 1 (weak) .. 255 (strong), used only if the phone supports it

  /// While the danger stays, vibrate again at most every 3 seconds.
  static const repeatEvery = Duration(seconds: 3);

  /// wait, vibrate, wait, vibrate, wait, vibrate (ms) = 3 short pulses, 800 ms in total.
  static const List<int> _pattern = [0, 200, 100, 200, 100, 200];

  // Warning sound (supervisor's request): a soft triple beep played together with the
  // vibration. Same 800 ms rhythm as the vibration pattern, so both start and end together.
  bool soundEnabled = true;
  static const _soundAsset = 'sounds/warning_beep.wav'; // = assets/sounds/warning_beep.wav
  final AudioPlayer _player = AudioPlayer();
  bool _soundReady = false;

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
    await _prepareSound();
  }

  /// Loads the beep once. It plays on the media volume (like the speech) and takes no
  /// audio focus, so it never stops the speech (stairs, money, room number) or other apps.
  Future<void> _prepareSound() async {
    try {
      await _player.setAudioContext(AudioContext(
        android: AudioContextAndroid(
          usageType: AndroidUsageType.assistanceNavigationGuidance,
          audioFocus: AndroidAudioFocus.none,
        ),
      ));
      await _player.setReleaseMode(ReleaseMode.stop); // keep the sound loaded after it ends
      await _player.setSource(AssetSource(_soundAsset));
      _soundReady = true;
    } catch (e) {
      debugPrint('Warning sound not available: $e');
      _soundReady = false;
    }
  }

  /// Plays the beep from the start. Errors are only logged: the vibration still works.
  Future<void> _beep() async {
    if (!soundEnabled || !_soundReady) return;
    try {
      await _player.stop(); // back to the start if the last beep is still playing
      await _player.resume();
    } catch (e) {
      debugPrint('Warning sound error: $e');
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
    unawaited(_beep()); // warning sound at the same moment as the vibration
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
