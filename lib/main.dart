import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'detection/yolo_detector.dart';
import 'detection/frame_input_cache.dart';
import 'detection/campus_detector.dart';
import 'detection/stairs_alert.dart';
import 'ocr/room_reader.dart';
import 'depth/colab_depth_client.dart';
import 'depth/frame_encoder.dart';
import 'ui/overlay_painter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const BasiratiApp());
}

class BasiratiApp extends StatelessWidget {
  const BasiratiApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(
      title: 'Basirati AI',
      debugShowCheckedModeBanner: false,
      home: DetectionScreen(),
    );
  }
}

/// Full currency package: local general, campus, helper and currency models.
/// Only depth estimation uses Colab.
class DetectionScreen extends StatefulWidget {
  const DetectionScreen({super.key});

  @override
  State<DetectionScreen> createState() => _DetectionScreenState();
}

class _DetectionScreenState extends State<DetectionScreen> {
  static const _keys = MethodChannel('basirati/keys');
  static const _preferenceKey = 'update10_colab_depth_url';

  final _detector = YoloDetector();
  final _frameInputs = FrameInputCache();
  // Models and feature settings from basirati_full_currency.zip.
  final _campus = CampusDetector(
    modelPath: 'assets/campus9_float32.tflite',
    labelsPath: 'assets/campus9_labels.txt',
    confThreshold: 0.4,
    obstacleLabels: {'stairs', 'trash bin', 'fire extinguisher', 'wet floor sign', 'traffic cone', 'bollard'},
  );
  final _helper = CampusDetector(
    modelPath: 'assets/helper_float32.tflite',
    labelsPath: 'assets/helper_labels.txt',
    confThreshold: 0.4,
    onlyLabels: {'handrail'},
  );
  final _money = CampusDetector(
    modelPath: 'assets/currency_float32.tflite',
    labelsPath: 'assets/currency_labels.txt',
    confThreshold: 0.6,
  );
  final _stairsAlert = StairsAlert();
  final _room = RoomReader();
  List<Detection> _campusResults = [];
  List<Detection> _stairsResults = [];
  List<Detection> _handrailResults = [];
  List<Detection> _moneyResults = [];
  bool _campusReady = false, _helperReady = false, _moneyReady = false;
  bool _handrailSaid = false;
  DateTime? _lastHandrailCheck;
  int _frameCount = 0, _moneyFramesLeft = 0, _roomFrameTries = 0;
  bool _moneyTotalOnly = false, _roomBusy = false, _roomFrameReading = false;
  final List<String?> _moneyVotes = [];
  static const _moneyWords = {
    '1 dinar': 'One dinar', '5 dinars': 'Five dinars', '10 dinars': 'Ten dinars',
    '20 dinars': 'Twenty dinars', '50 dinars': 'Fifty dinars',
    '5 qirsh': 'Five piasters', '10 qirsh': 'Ten piasters',
    'quarter dinar': 'Quarter dinar', 'half dinar': 'Half dinar',
  };
  static const _moneyValue = {
    '1 dinar': 100, '5 dinars': 500, '10 dinars': 1000, '20 dinars': 2000, '50 dinars': 5000,
    '5 qirsh': 5, '10 qirsh': 10, 'quarter dinar': 25, 'half dinar': 50,
  };


  final _tts = FlutterTts();
  final _http = http.Client();
  late final ColabDepthClient _depthClient = ColabDepthClient(_http);

  CameraController? _controller;
  List<Detection> _results = const [];
  List<DepthEstimate> _distances = const [];
  bool _busy = false;
  bool _uploading = false;
  bool _modelReady = false;
  int _session = 0;
  DateTime _lastUpload = DateTime.fromMillisecondsSinceEpoch(0);
  String _status = 'Starting camera…';
  String? _colabUrl;
  String? _colabWarning;

  @override
  void initState() {
    super.initState();
    unawaited(WakelockPlus.enable().catchError((Object _) {}));
    _keys.setMethodCallHandler(_onKey);
    unawaited(_start());
    unawaited(_restoreColabUrl());
  }

  Future<void> _restoreColabUrl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_preferenceKey);
      if (saved == null || saved.isEmpty || !mounted) return;
      await _applyColabUrl(saved, save: false);
    } catch (error) {
      if (mounted) {
        setState(() => _colabWarning = 'Colab URL not restored: $error');
      }
    }
  }

  Future<void> _start() async {
    CameraController? pending;
    try {
      await _detector.load();
      _modelReady = true;
      try { await _campus.load(); _campusReady = true; } catch (e) { debugPrint('Campus model not loaded: $e'); }
      try { await _helper.load(); _helperReady = true; } catch (e) { debugPrint('Helper model not loaded: $e'); }
      try { await _money.load(); _moneyReady = true; } catch (e) { debugPrint('Money model not loaded: $e'); }

      await _tts.setLanguage('en-US');
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw StateError('No camera found');
      }
      final back = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      pending = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await pending.initialize();
      if (!mounted) {
        await pending.dispose();
        return;
      }
      setState(() {
        _controller = pending;
        _status = 'Phone YOLO11 started. Local detection active.';
      });
      await pending.startImageStream(_onFrame);
      unawaited(_speak('Started'));
    } catch (error) {
      if (pending != null && !identical(pending, _controller)) {
        await pending.dispose();
      }
      if (mounted) setState(() => _status = 'Camera/YOLO error: $error');
    }
  }

  void _onFrame(CameraImage image) {
    final camera = _controller;
    if (_busy || camera == null || !mounted) return;
    _busy = true;
    final start = DateTime.now();
    try {
      final rotation = camera.description.sensorOrientation;
      _frameInputs.beginFrame();
      final results = _detector.detect(image, rotation, frameCache: _frameInputs);
      final freshCampus = _checkCampus(image, rotation);
      _checkRoomFrame(image, rotation);
      _checkMoney(image, rotation);
      final durationMs = DateTime.now().difference(start).inMilliseconds;
      if (!mounted) return;
      setState(() {
        _results = results;
        _status = '${results.length} objects · $durationMs ms per YOLO frame'
            ' · ${_colabUrl == null ? 'Colab not connected' : 'Colab connected'}';
      });

      final url = _colabUrl;
      final now = DateTime.now();
      if (url != null && (results.isNotEmpty || freshCampus.isNotEmpty) && !_uploading &&
          now.difference(_lastUpload) >= const Duration(milliseconds: 1800)) {
        _uploading = true;
        _lastUpload = now;
        final session = _session;
        // jpegFromCameraFrame copies all planes synchronously, then encodes
        // in a worker isolate. It never calls takePicture during streaming.
        unawaited(_requestDistances(
          image,
          camera.description.sensorOrientation,
          List<Detection>.unmodifiable([...results, ...freshCampus]),
          url,
          session,
          now,
        ));
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'YOLO detection error: $error');
    } finally {
      _busy = false;
    }
  }

  Future<void> _requestDistances(
    CameraImage frame,
    int rotation,
    List<Detection> sent,
    String baseUrl,
    int session,
    DateTime capturedAt,
  ) async {
    try {
      final jpeg = await jpegFromCameraFrame(frame, rotation);
      if (!mounted || session != _session || _colabUrl != baseUrl) return;
      final distances = await _depthClient.estimate(
        baseUrl: baseUrl,
        jpeg: jpeg,
        detections: sent,
      );
      if (!mounted || session != _session || _colabUrl != baseUrl) return;
      // Don't apply old measurements to a live, moving camera picture.
      if (DateTime.now().difference(capturedAt) >
          const Duration(seconds: 6)) {
        return;
      }
      setState(() {
        _distances = distances;
        _colabWarning = null;
      });
    } catch (error) {
      if (mounted && session == _session && _colabUrl == baseUrl) {
        setState(() => _colabWarning = 'Distance server: $error');
      }
    } finally {
      _uploading = false;
    }
  }

  Future<void> _applyColabUrl(String value, {bool save = true}) async {
    final url = value.trim().replaceFirst(RegExp(r'/+$'), '');
    if (url.isEmpty) {
      ++_session;
      if (mounted) {
        setState(() {
          _colabUrl = null;
          _colabWarning = null;
          _distances = const [];
        });
      }
      if (save) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_preferenceKey);
      }
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        uri.path != '') {
      throw const FormatException('Paste only the HTTPS base URL from Colab.');
    }
    await _depthClient.checkHealth(url);
    if (!mounted) return;
    ++_session;
    setState(() {
      _colabUrl = url;
      _colabWarning = null;
      _distances = const [];
    });
    if (save) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_preferenceKey, url);
    }
  }

  Future<void> _showColabSettings() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ColabSettingsDialog(
        initialUrl: _colabUrl ?? '',
        applyUrl: _applyColabUrl,
      ),
    );
  }

  /// Campus model runs every third frame. Distances use only detections
  /// generated from the frame being sent, not cached boxes from older frames.
  List<Detection> _checkCampus(CameraImage image, int rotation) {
    if (!_campusReady || _frameCount++ % 3 != 0) return [];
    try {
      final all = _campus.detect(image, rotation, frameCache: _frameInputs);
      _stairsResults = all.where((d) => d.label == 'stairs').toList();
      _campusResults = all.where((d) => d.label != 'stairs').toList();
      final message = _stairsAlert.update(_stairsResults, DateTime.now());
      final say = _withHandrail(image, rotation, message);
      if (say != null) unawaited(_speak(say));
      return all;
    } catch (e) {
      _campusReady = false;
      _stairsResults = [];
      _campusResults = [];
      debugPrint('Campus model error: $e');
      return [];
    }
  }

  String? _withHandrail(CameraImage image, int rotation, String? stairsMessage) {
    if (!_helperReady) return stairsMessage;
    if (!_stairsAlert.active) {
      _handrailSaid = false;
      _handrailResults = [];
      return stairsMessage;
    }
    if (_handrailSaid) return stairsMessage;
    final now = DateTime.now();
    final last = _lastHandrailCheck;
    if (stairsMessage == null && last != null && now.difference(last) < const Duration(seconds: 1)) return null;
    _lastHandrailCheck = now;
    try {
      final rails = _helper.detect(image, rotation, frameCache: _frameInputs);
      _handrailResults = rails;
      if (rails.isEmpty) return stairsMessage;
      _handrailSaid = true;
      final best = rails.reduce((a, b) => a.score >= b.score ? a : b);
      final where = best.direction == 'left' ? 'on your left' : best.direction == 'right' ? 'on your right' : 'ahead';
      return stairsMessage == null ? 'Handrail $where' : '$stairsMessage, handrail $where';
    } catch (e) {
      _helperReady = false;
      _handrailResults = [];
      debugPrint('Helper model error: $e');
      return stairsMessage;
    }
  }

  void _startMoneyCheck({bool totalOnly = false}) {
    if (!_moneyReady) {
      unawaited(_speak('Money reading is not available'));
      return;
    }
    if (_moneyFramesLeft > 0) return;
    _moneyVotes.clear();
    _moneyTotalOnly = totalOnly;
    _moneyFramesLeft = 6;
    unawaited(_speak('Checking money'));
  }

  void _checkMoney(CameraImage image, int rotation) {
    if (_moneyFramesLeft <= 0) return;
    _moneyFramesLeft--;
    try {
      final items = _oneBoxPerItem(_money.detect(image, rotation, frameCache: _frameInputs));
      _moneyResults = items;
      final labels = items.map((d) => d.label).toList()..sort();
      _moneyVotes.add(labels.isEmpty ? null : labels.join('|'));
      final last3 = _moneyVotes.length > 3 ? _moneyVotes.sublist(_moneyVotes.length - 3) : _moneyVotes;
      for (final seen in last3.whereType<String>().toSet()) {
        if (last3.where((v) => v == seen).length >= 2) {
          _moneyFramesLeft = 0;
          _moneyResults = [];
          final pieces = seen.split('|');
          unawaited(_speak(_moneyTotalOnly ? _moneyTotal(pieces) : _moneySentence(pieces)));
          return;
        }
      }
      if (_moneyFramesLeft == 0) {
        _moneyResults = [];
        unawaited(_speak('Not sure. Show one note at a time, or spread the coins on your hand'));
      }
    } catch (e) {
      _moneyReady = false;
      _moneyFramesLeft = 0;
      _moneyResults = [];
      debugPrint('Money model error: $e');
      unawaited(_speak('Money reading failed'));
    }
  }

  List<Detection> _oneBoxPerItem(List<Detection> found) {
    final sorted = [...found]..sort((a, b) => b.score.compareTo(a.score));
    final kept = <Detection>[];
    for (final d in sorted) {
      final overlaps = kept.any((k) {
        final w = (d.right < k.right ? d.right : k.right) - (d.left > k.left ? d.left : k.left);
        final h = (d.bottom < k.bottom ? d.bottom : k.bottom) - (d.top > k.top ? d.top : k.top);
        if (w <= 0 || h <= 0) return false;
        final small = d.width * d.height < k.width * k.height ? d.width * d.height : k.width * k.height;
        return small > 0 && w * h / small > 0.6;
      });
      if (!overlaps) kept.add(d);
    }
    return kept;
  }

  String _moneyTotal(List<String> labels) {
    final total = labels.fold<int>(0, (sum, l) => sum + (_moneyValue[l] ?? 0));
    final dinars = total ~/ 100, piasters = total % 100;
    final text = [
      if (dinars > 0) '$dinars ${dinars == 1 ? 'dinar' : 'dinars'}',
      if (piasters > 0) '$piasters piasters',
    ].join(' and ');
    return 'Total $text';
  }

  String _moneySentence(List<String> labels) {
    if (labels.length == 1) return _moneyWords[labels.first] ?? labels.first;
    final counts = <String, int>{};
    for (final l in labels) { counts[l] = (counts[l] ?? 0) + 1; }
    final order = counts.keys.toList()..sort((a, b) => (_moneyValue[b] ?? 0).compareTo(_moneyValue[a] ?? 0));
    final parts = order.map((l) {
      final word = _moneyWords[l] ?? l;
      return counts[l] == 1 ? word : '${counts[l]} times $word';
    }).join(', ');
    return '${labels.length} pieces. $parts';
  }

  Future<void> _readRoom() async {
    final c = _controller;
    if (_roomBusy || c == null) return;
    _roomBusy = true;
    unawaited(_speak('Reading room number'));
    try {
      final number = await _room.readFromPhoto(c);
      if (mounted) _sayRoom(number);
      _roomBusy = false;
    } catch (e) {
      if (!mounted) return;
      debugPrint('Room photo failed, reading live frames instead: $e');
      _roomFrameTries = 3;
    }
  }

  void _checkRoomFrame(CameraImage image, int rotation) {
    if (_roomFrameTries <= 0 || _roomFrameReading) return;
    _roomFrameReading = true;
    _roomFrameTries--;
    try {
      unawaited(_room.readFromFrame(image, rotation).then<void>((number) {
        _roomFrameReading = false;
        if (!mounted) return;
        if (number != null || _roomFrameTries <= 0) {
          _roomFrameTries = 0;
          _roomBusy = false;
          _sayRoom(number);
        }
      }).catchError((Object e) => _roomFailed(e)));
    } catch (e) { _roomFailed(e); }
  }

  void _roomFailed(Object e) {
    _roomFrameReading = false;
    _roomFrameTries = 0;
    _roomBusy = false;
    debugPrint('Room number error: $e');
    if (mounted) unawaited(_speak('Room number reading failed'));
  }

  void _sayRoom(String? number) {
    unawaited(_speak(number != null ? RoomReader.spoken(number) : 'No room number found. Step back and face the sign'));
  }

  Future<void> _onKey(MethodCall call) async {
    if (call.method == 'volumeUpLong') {
      _describeObjects();
    } else if (call.method == 'volumeUpShort') {
      unawaited(_readRoom());
    } else if (call.method == 'volumeDownShort') {
      _startMoneyCheck();
    } else if (call.method == 'volumeDownDouble') {
      _startMoneyCheck(totalOnly: true);
    }
  }

  /// Original ZIP voice feature, enhanced with distances when Colab returns.
  void _describeObjects() {
    final results = [..._results, ..._stairsResults, ..._campusResults];
    if (results.isEmpty) {
      unawaited(_speak("I don't see any objects"));
      return;
    }
    final groups = <String, int>{};
    for (final d in results) {
      final estimate = estimateForObject(d, _distances, DateTime.now());
      final meters = estimate == null ? '' :
          ', about ${estimate.meters.toStringAsFixed(1)} meters';
      final key = '${d.label}|${d.direction}$meters';
      groups[key] = (groups[key] ?? 0) + 1;
    }
    final phrases = groups.entries.map((entry) {
      final parts = entry.key.split('|');
      final label = parts[0];
      final directionAndDistance = parts[1];
      final plural = label == 'person' ? 'people' : label == 'bookshelf' ? 'bookshelves' : label.endsWith('s') ? label : '${label}s';
      final name = entry.value > 1 ? '${entry.value} $plural' : label;
      final where = directionAndDistance.startsWith('left')
          ? 'on your left'
          : directionAndDistance.startsWith('right')
              ? 'on your right'
              : 'ahead';
      final comma = directionAndDistance.indexOf(',');
      final distance = comma >= 0 ? directionAndDistance.substring(comma) : '';
      return '$name $where$distance';
    });
    unawaited(_speak(phrases.join(', ')));
  }

  Future<void> _speak(String text) async {
    await _tts.stop();
    await _tts.speak(text);
  }

  @override
  void dispose() {
    ++_session;
    _keys.setMethodCallHandler(null);
    final camera = _controller;
    if (camera != null) {
      unawaited(() async {
        if (camera.value.isStreamingImages) {
          await camera.stopImageStream();
        }
        await camera.dispose();
        if (_modelReady) _detector.close();
      }());
    } else if (_modelReady) {
      _detector.close();
    }
    _campus.close();
    _helper.close();
    _money.close();
    _room.close();
    _http.close();
    unawaited(_tts.stop());
    unawaited(WakelockPlus.disable().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            if (camera != null && camera.value.isInitialized)
              Center(
                child: AspectRatio(
                  aspectRatio: 1 / camera.value.aspectRatio,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CameraPreview(camera),
                      CustomPaint(painter: OverlayPainter([..._results, ..._stairsResults, ..._campusResults], _distances)),
                      CustomPaint(painter: OverlayPainter([..._handrailResults, ..._moneyResults], const [], showDistance: false)),
                    ],
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: Container(
                color: const Color(0xCC0F1B3D),
                padding: const EdgeInsets.fromLTRB(12, 8, 50, 8),
                child: ExcludeSemantics(
                  child: Text(
                    _colabWarning == null ? _status : '$_status\n$_colabWarning',
                    maxLines: 3,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                onPressed: _showColabSettings,
                icon: const Icon(Icons.settings, color: Colors.white),
                tooltip: 'Connect Google Colab distance',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Owns its controller until the dialog is actually unmounted, including
/// the route's closing animation.
class _ColabSettingsDialog extends StatefulWidget {
  const _ColabSettingsDialog({
    required this.initialUrl,
    required this.applyUrl,
  });

  final String initialUrl;
  final Future<void> Function(String) applyUrl;

  @override
  State<_ColabSettingsDialog> createState() => _ColabSettingsDialogState();
}

class _ColabSettingsDialogState extends State<_ColabSettingsDialog> {
  late final TextEditingController _input;
  bool _connecting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _input = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _submit(String url) async {
    if (_connecting) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _connecting = true;
      _errorMessage = null;
    });
    try {
      await widget.applyUrl(url);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _connecting = false;
        _errorMessage = error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_connecting,
      child: AlertDialog(
        title: const Text('Connect distance to Colab'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('YOLO detection runs on the phone. Paste the '
                'Update 10 API PUBLIC URL for distance estimates.'),
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              enabled: !_connecting,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Colab HTTPS URL',
                hintText: 'https://example.trycloudflare.com',
                border: OutlineInputBorder(),
              ),
            ),
            if (_errorMessage != null)
              Text(_errorMessage!, style: const TextStyle(color: Colors.red)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _connecting ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: _connecting ? null : () => _submit(''),
            child: const Text('Disconnect'),
          ),
          FilledButton(
            onPressed: _connecting ? null : () => _submit(_input.text),
            child: Text(_connecting ? 'Connecting…' : 'Connect'),
          ),
        ],
      ),
    );
  }
}
