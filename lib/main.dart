import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'depth/colab_depth_client.dart';
import 'depth/frame_encoder.dart';

import 'detection/campus_detector.dart';
import 'detection/stairs_detector.dart'; // StairsAlert (when to say "Stairs ahead")
import 'detection/yolo_detector.dart';
import 'ocr/room_reader.dart';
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

/// Opens the camera automatically and runs object detection on the live stream.
/// Phase 1: boxes are drawn for team testing.
/// Long-press Volume Up: says which objects are in front. No on-screen buttons:
/// the app is used exactly like a blind user would use it.
class DetectionScreen extends StatefulWidget {
  const DetectionScreen({super.key});

  @override
  State<DetectionScreen> createState() => _DetectionScreenState();
}

class _DetectionScreenState extends State<DetectionScreen> {
  // Volume keys come from android/.../MainActivity.kt through this channel.
  static const _keys = MethodChannel('basirati/keys');

  static const _preferenceKey = 'update10_colab_depth_url';
  final _http = http.Client();
  late final ColabDepthClient _depthClient = ColabDepthClient(_http);
  List<DepthEstimate> _distances = const [];
  bool _uploading = false;
  int _session = 0;
  DateTime _lastUpload = DateTime.fromMillisecondsSinceEpoch(0);
  String? _colabUrl;
  String? _colabWarning;
  bool _modelReady = false;
  final _detector = YoloDetector();
  final _tts = FlutterTts();
  CameraController? _controller;
  List<Detection> _results = [];
  bool _busy = false;
  String _status = 'Starting camera…';

  // ---------- Stairs (added) ----------
  // Campus model (campus9): finds the stairs and 8 more campus objects.
  // It replaces the stairs-only model.
  final _campus = CampusDetector(
    modelPath: 'assets/campus9_float32.tflite',
    labelsPath: 'assets/campus9_labels.txt',
    confThreshold: 0.4,
    ignoredLabels: {'handrail'}, // only matters if the 10-class model is used
    obstacleLabels: {'stairs', 'trash bin', 'fire extinguisher', 'wet floor sign', 'traffic cone', 'bollard'},
  );
  List<Detection> _campusResults = []; // everything except stairs (stairs go to _stairsResults)

  // Helper model (room sign + handrail): only the handrail is used, at most once a second.
  // While stairs are around: "Stairs ahead, handrail on your right".
  // With NO stairs seen (added): early warning, because the chest camera often cannot see
  // stairs going DOWN, but the handrail is high and visible: "Careful, handrail ahead, stairs may be near".
  final _helper = CampusDetector(
    modelPath: 'assets/helper_float32.tflite',
    labelsPath: 'assets/helper_labels.txt',
    confThreshold: 0.4,
    onlyLabels: {'handrail'},
  );
  bool _helperReady = false;
  bool _handrailSaid = false;
  DateTime? _lastHandrailCheck;
  List<Detection> _handrailResults = [];
  final List<bool> _railHistory = [];   // early warning: handrail seen in the last checks?
  bool _railWarned = false;             // early warning already said
  DateTime? _railLastSeen;
  static const _railEarlyScore = 0.6;   // stricter than with stairs (0.4): fewer false warnings
  static const _railForget = Duration(seconds: 8); // no handrail for 8 s -> can warn again
  DateTime? _railCheckUntil;            // after the warning: time to tilt the phone and look
  static const _railCheckTime = Duration(seconds: 6);

  // Money (Volume Down, added): which Jordanian banknote / coin is in front of the camera.
  // It speaks only when sure: score 0.7 or more and the same value in 2 of the last 3 frames.
  // Money model v3 (fine-tuned 3 times with our own coin photos). On 36 test photos it never saw:
  // 0.6 -> 69% right, 6% wrong; 0.7 -> 61% right, 3% wrong; 0.8 -> 50% right, 3% wrong.
  // 0.7 = same few wrong answers as 0.8, but more right answers.
  final _money = CampusDetector(
    modelPath: 'assets/currency_float32.tflite',
    labelsPath: 'assets/currency_labels.txt',
    confThreshold: 0.7,
  );
  bool _moneyReady = false;
  int _moneyFramesLeft = 0;            // > 0 while a money check runs
  bool _moneyTotalOnly = false;        // true = two presses: say only the total
  final List<String?> _moneyVotes = []; // what was seen in each checked frame, e.g. "10 dinars|half dinar" (null = nothing sure)
  List<Detection> _moneyResults = [];
  static const _moneyWords = {
    '1 dinar': 'One dinar',
    '5 dinars': 'Five dinars',
    '10 dinars': 'Ten dinars',
    '20 dinars': 'Twenty dinars',
    '50 dinars': 'Fifty dinars',
    '5 qirsh': 'Five piasters',
    '10 qirsh': 'Ten piasters',
    'quarter dinar': 'Quarter dinar',
    'half dinar': 'Half dinar',
    // new model (10 classes): the side that looks the same on 5 and 10 piasters
    'small coin back': 'Small coin face down',
  };
  // Value of each class in piasters (qirsh), 1 dinar = 100 piasters.
  static const _moneyValue = {
    '1 dinar': 100, '5 dinars': 500, '10 dinars': 1000, '20 dinars': 2000, '50 dinars': 5000,
    '5 qirsh': 5, '10 qirsh': 10, 'quarter dinar': 25, 'half dinar': 50,
  };

  // Room number (short press): ML Kit reads the 4-digit number from a full photo.
  final _room = RoomReader();
  bool _roomBusy = false;        // a room reading is running
  int _roomFrameTries = 0;       // backup: how many live frames are still to be read
  bool _roomFrameReading = false;
  final _stairsAlert = StairsAlert();
  bool _stairsReady = false;
  int _frameCount = 0;

  // Stairs direction model (added): "stairs up" / "stairs down". Runs only when stairs are
  // seen (or a handrail is seen, or during the tilt check), never on every frame.
  // Says the direction only at score 0.5+ AND the same direction in 2 of the last 3 checks;
  // otherwise just "Stairs ahead". On 40 university photos: 58% right, 0% wrong at 0.5.
  final _stairsDir = CampusDetector(
    modelPath: 'assets/stairsdir_float32.tflite',
    labelsPath: 'assets/stairsdir_labels.txt',
    confThreshold: 0.5,
  );
  bool _dirReady = false;
  final List<String?> _dirVotes = [];     // while stairs are seen
  final List<String?> _railDirVotes = []; // while a handrail is seen with no stairs / tilt check
  List<Detection> _stairsResults = [];

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable(); // keep the screen on, or the camera stops
    _keys.setMethodCallHandler(_onKey);
    _start();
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
    try {
      await _detector.load();
      _modelReady = true;
      if (!mounted) { _detector.close(); return; }
      // Campus model: if it fails to load, the rest of the app keeps working.
      try {
        await _campus.load();
        _stairsReady = true;
      } catch (e) {
        debugPrint('Campus model not loaded: $e');
      }
      try {
        await _money.load();
        _moneyReady = true;
      } catch (e) {
        debugPrint('Money model not loaded: $e');
      }
      try {
        await _helper.load();
        _helperReady = true;
      } catch (e) {
        debugPrint('Helper model not loaded: $e');
      }
      try {
        await _stairsDir.load();
        _dirReady = true;
      } catch (e) {
        debugPrint('Stairs direction model not loaded: $e');
      }
      await _tts.setLanguage('en-US');
      _tts.setCompletionHandler(_onSpeechDone); // speech priority (added)

      final cameras = await availableCameras();
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      // The camera plugin asks for the camera permission here (first time only).
      final controller = CameraController(
        back,
        ResolutionPreset.high, // was medium: the room-number photo was too small (3 read as 1)
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();
      if (!mounted) return;
      setState(() {
        _controller = controller;
        _status = 'Started';
      });
      await controller.startImageStream(_onFrame);
      _speak('Started');
    } catch (e) {
      if (mounted) setState(() => _status = 'Error: $e');
    }
  }

  void _onFrame(CameraImage image) {
    // Skip frames while the model is busy, so we always use a recent frame.
    if (_busy || _controller == null) return;
    _busy = true;
    final start = DateTime.now();
    try {
      final results =
          _detector.detect(image, _controller!.description.sensorOrientation);
      final freshCampus = _checkStairs(image);
      _checkRoomFrame(image);
      _checkMoney(image);
      _checkChair(results);
      final ms = DateTime.now().difference(start).inMilliseconds;
      final fps = ms > 0 ? 1000 ~/ ms : 0;
      final cleaned = _cleanCoco(results);
      if (mounted) {
        setState(() {
          _results = cleaned;
          _status = '${cleaned.length} objects · $ms ms per frame (about $fps FPS)'
              ' · ${_colabUrl == null ? 'Colab not connected' : 'Colab connected'}';
        });
      }
      final url = _colabUrl;
      final now = DateTime.now();
      final sent = [...cleaned, ...freshCampus];
      if (mounted && url != null && sent.isNotEmpty && !_uploading &&
          now.difference(_lastUpload) >= const Duration(milliseconds: 1800)) {
        _uploading = true;
        _lastUpload = now;
        unawaited(_requestDistances(image, _controller!.description.sensorOrientation,
            List<Detection>.unmodifiable(sent), url, _session, now));
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Detection error: $e');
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
    final url = value.trim().replaceFirst(RegExp(r'/+: stairs + 8 campus objects.
  /// Any error turns this check off; the rest of the app keeps working.
  List<Detection> _checkStairs(CameraImage image) {
    if (!_stairsReady) return const [];
    _frameCount++;
    if (_frameCount % 3 != 1) return const [];
    try {
      final all = _campus.detect(image, _controller!.description.sensorOrientation);
      _stairsResults = all.where((d) => d.label == 'stairs').toList();
      _campusResults = all.where((d) => d.label != 'stairs').toList();
      // direction model: when campus9 sees stairs, and during the tilt check (then it also
      // looks for stairs by itself). Run once per check.
      final tilting = _railCheckUntil != null;
      final dir = (_stairsResults.isNotEmpty || tilting) ? _direction(image) : null;
      _vote(_dirVotes, _stairsResults.isNotEmpty ? dir : null);
      if (tilting) _vote(_railDirVotes, dir);
      final message = _withDirection(_stairsAlert.update(_stairsResults, DateTime.now()), _dirVotes);
      final say = _withHandrail(image, message);
      if (say != null) _speak(say, urgent: true); // stairs / handrail = safety: goes first
      return all;
    } catch (e) {
      _stairsReady = false;
      _stairsResults = [];
      _campusResults = [];
      debugPrint('Campus model error: $e');
      return const [];
    }
  }

  // ---------- Handrail (added) ----------
  /// While stairs are around, looks for the handrail (helper model, at most once a second)
  /// and says it once: "Stairs ahead, handrail on your right" or later "Handrail on your right".
  String? _withHandrail(CameraImage image, String? stairsMessage) {
    // After an early handrail warning the user tilts the phone down for 6 s:
    // stairs found -> "Yes, stairs ahead"; nothing found -> "No stairs seen".
    final until = _railCheckUntil;
    if (until != null) {
      final dir = _agreed(_railDirVotes);
      if (stairsMessage == null && dir != null) stairsMessage = 'Stairs going $dir ahead';
      if (stairsMessage != null) {
        _railCheckUntil = null;
        stairsMessage = 'Yes, ${stairsMessage[0].toLowerCase()}${stairsMessage.substring(1)}';
      } else if (DateTime.now().isAfter(until)) {
        _railCheckUntil = null;
        if (!_stairsAlert.active) return 'No stairs seen. Still, walk carefully';
      }
    }
    if (!_helperReady) return stairsMessage;
    if (!_stairsAlert.active) {
      _handrailSaid = false;
      return stairsMessage ?? _earlyHandrail(image);
    }
    // stairs are around: no early warning needed, and none right after the stairs end
    _railWarned = true;
    _railLastSeen = DateTime.now();
    if (_handrailSaid) return stairsMessage;
    final now = DateTime.now();
    final last = _lastHandrailCheck;
    if (stairsMessage == null && last != null && now.difference(last) < const Duration(seconds: 1)) {
      return null;
    }
    _lastHandrailCheck = now;
    try {
      final rails = _helper.detect(image, _controller!.description.sensorOrientation);
      _handrailResults = rails;
      if (rails.isEmpty) return stairsMessage;
      _handrailSaid = true;
      final best = rails.reduce((a, b) => a.score >= b.score ? a : b);
      final where = best.direction == 'left'
          ? 'on your left'
          : best.direction == 'right'
              ? 'on your right'
              : 'ahead';
      return stairsMessage == null ? 'Handrail $where' : '$stairsMessage, handrail $where';
    } catch (e) {
      debugPrint('Helper model error: $e');
      _helperReady = false;
      _handrailResults = [];
      return stairsMessage;
    }
  }

  /// No stairs seen: check for a handrail once a second. Seen (score 0.6+) in 2 of the
  /// last 3 checks -> warn once. Warn again only after no handrail for 8 seconds.
  String? _earlyHandrail(CameraImage image) {
    final now = DateTime.now();
    final last = _lastHandrailCheck;
    if (last != null && now.difference(last) < const Duration(seconds: 1)) return null;
    _lastHandrailCheck = now;
    try {
      final rails = _helper
          .detect(image, _controller!.description.sensorOrientation)
          .where((d) => d.score >= _railEarlyScore)
          .toList();
      _handrailResults = rails;
      _railHistory.add(rails.isNotEmpty);
      if (_railHistory.length > 3) _railHistory.removeAt(0);
      if (rails.isNotEmpty) _railLastSeen = now;
      _vote(_railDirVotes, rails.isNotEmpty ? _direction(image) : null);

      if (_railWarned) {
        final seen = _railLastSeen;
        if (seen == null || now.difference(seen) > _railForget) _railWarned = false;
        return null;
      }
      if (rails.isEmpty || _railHistory.where((x) => x).length < 2) return null;
      _railWarned = true;
      final best = rails.reduce((a, b) => a.score >= b.score ? a : b);
      final where = best.direction == 'left'
          ? 'on your left'
          : best.direction == 'right'
              ? 'on your right'
              : 'ahead';
      // The direction model already sees the stairs: no need to tilt the phone.
      final dir = _agreed(_railDirVotes);
      if (dir != null) return 'Stairs going $dir ahead, handrail $where';
      _railDirVotes.clear();
      _railCheckUntil = now.add(_railCheckTime);
      return 'Careful, handrail $where, stairs may be near. Tilt the phone down to check';
    } catch (e) {
      debugPrint('Helper model error: $e');
      _helperReady = false;
      _handrailResults = [];
      return null;
    }
  }

  // ---------- Stairs direction helpers (added) ----------
  /// 'up', 'down' or null (no stairs, or score under 0.5). Any error turns the model off.
  String? _direction(CameraImage image) {
    if (!_dirReady) return null;
    try {
      final found = _stairsDir.detect(image, _controller!.description.sensorOrientation);
      if (found.isEmpty) return null;
      final best = found.reduce((a, b) => a.score >= b.score ? a : b);
      return best.label == 'stairs down' ? 'down' : 'up';
    } catch (e) {
      debugPrint('Stairs direction model error: $e');
      _dirReady = false;
      return null;
    }
  }

  void _vote(List<String?> votes, String? value) {
    votes.add(value);
    if (votes.length > 3) votes.removeAt(0);
  }

  /// The direction seen in 2 of the last 3 checks, or null.
  String? _agreed(List<String?> votes) {
    for (final d in const ['up', 'down']) {
      if (votes.where((v) => v == d).length >= 2) return d;
    }
    return null;
  }

  /// "Stairs ahead" -> "Stairs going down ahead" when the direction is sure.
  String? _withDirection(String? message, List<String?> votes) {
    final dir = _agreed(votes);
    if (message == null || dir == null || !message.startsWith('Stairs ')) return message;
    return 'Stairs going $dir ${message.substring(7)}';
  }

  // ---------- COCO clean-up (added) ----------
  /// The general COCO model does not know our campus objects, so it gives them the closest
  /// COCO name: a handrail -> "bench", a bookshelf -> "refrigerator".
  /// 1) If a COCO box sits on a campus9 / handrail box, the campus name wins (COCO box removed).
  /// 2) "bench" and "refrigerator" are rare on campus and are the usual wrong names,
  ///    so they need a higher score (0.7), and "bench" is not said at all while stairs are around.
  static const _cocoStrict = {'bench', 'refrigerator'};
  List<Detection> _cleanCoco(List<Detection> coco) {
    try {
      final ours = [..._stairsResults, ..._campusResults, ..._handrailResults];
      return coco.where((d) {
        if (ours.any((o) => _sameThing(d, o))) return false;
        if (_cocoStrict.contains(d.label) && d.score < 0.7) return false;
        if (d.label == 'bench' && _stairsAlert.active) return false;
        return true;
      }).toList();
    } catch (e) {
      debugPrint('COCO clean-up error: $e');
      return coco; // if anything goes wrong, keep the old behaviour
    }
  }

  /// true when most of the smaller box is inside the other one.
  bool _sameThing(Detection a, Detection b) {
    final w = (a.right < b.right ? a.right : b.right) - (a.left > b.left ? a.left : b.left);
    final h = (a.bottom < b.bottom ? a.bottom : b.bottom) - (a.top > b.top ? a.top : b.top);
    if (w <= 0 || h <= 0) return false;
    final small = (a.width * a.height < b.width * b.height) ? a.width * a.height : b.width * b.height;
    return small > 0 && (w * h) / small > 0.5;
  }

  // ---------- Empty chair (added, no new model) ----------
  /// Volume Up twice: looks at the next 5 frames of the COCO model.
  /// A chair is "taken" when a person box covers a good part of it, otherwise it is empty.
  int _chairFramesLeft = 0;
  int _bestEmpty = 0, _chairsSeen = 0;
  Detection? _nearestEmpty;

  void _startChairSearch() {
    if (_chairFramesLeft > 0) return; // already searching
    _chairFramesLeft = 5;
    _bestEmpty = 0;
    _chairsSeen = 0;
    _nearestEmpty = null;
    _speak('Looking for an empty chair');
  }

  void _checkChair(List<Detection> coco) {
    if (_chairFramesLeft <= 0) return;
    _chairFramesLeft--;
    try {
      final clean = _cleanCoco(coco);
      final chairs = clean.where((d) => d.label == 'chair' || d.label == 'couch').toList();
      final people = clean.where((d) => d.label == 'person').toList();
      final empty = chairs.where((c) => !people.any((p) => _personOnChair(p, c))).toList();
      if (chairs.length > _chairsSeen) _chairsSeen = chairs.length;
      if (empty.length > _bestEmpty || (empty.isNotEmpty && _nearestEmpty == null)) {
        _bestEmpty = empty.length;
        // the biggest box is the closest chair
        _nearestEmpty = empty.reduce((a, b) => a.width * a.height >= b.width * b.height ? a : b);
      }
      if (_chairFramesLeft > 0) return;
      final near = _nearestEmpty;
      if (near != null) {
        final where = near.direction == 'ahead' ? 'ahead' : 'on your ${near.direction}';
        _speak(_bestEmpty == 1
            ? 'Empty chair $where'
            : '$_bestEmpty empty chairs, the closest one $where');
      } else if (_chairsSeen > 0) {
        _speak('All chairs here are taken');
      } else {
        _speak('No chairs seen. Turn slowly and try again');
      }
    } catch (e) {
      debugPrint('Empty chair error: $e');
      _chairFramesLeft = 0;
      _speak('Chair search failed');
    }
  }

  /// A person sits on a chair when the person box covers 30% or more of the chair box.
  bool _personOnChair(Detection p, Detection c) {
    final w = (p.right < c.right ? p.right : c.right) - (p.left > c.left ? p.left : c.left);
    final h = (p.bottom < c.bottom ? p.bottom : c.bottom) - (p.top > c.top ? p.top : c.top);
    if (w <= 0 || h <= 0) return false;
    final chairArea = c.width * c.height;
    return chairArea > 0 && (w * h) / chairArea >= 0.3;
  }

  // ---------- Money (added) ----------
  /// Volume Down: check the next 6 frames for a banknote or coin.
  void _startMoneyCheck({bool totalOnly = false}) {
    if (!_moneyReady) {
      _speak('Money reading is not available');
      return;
    }
    if (_moneyFramesLeft > 0) return; // already checking
    _moneyVotes.clear();
    _moneyTotalOnly = totalOnly;
    _moneyFramesLeft = 6;
    _speak('Checking money');
  }

  void _checkMoney(CameraImage image) {
    if (_moneyFramesLeft <= 0) return;
    _moneyFramesLeft--;
    try {
      final found = _money.detect(image, _controller!.description.sensorOrientation);
      final items = _oneBoxPerItem(found);
      _moneyResults = items;
      // The same note/coin seen as 2 values in one frame -> keep the stronger one (done above).
      final labels = items.map((d) => d.label).toList()..sort();
      _moneyVotes.add(labels.isEmpty ? null : labels.join('|'));
      final last3 = _moneyVotes.length > 3 ? _moneyVotes.sublist(_moneyVotes.length - 3) : _moneyVotes;
      for (final seen in last3.whereType<String>().toSet()) {
        if (last3.where((v) => v == seen).length >= 2) {
          _moneyFramesLeft = 0;
          _moneyResults = [];
          final pieces = seen.split('|');
          _speak(_moneyTotalOnly ? _moneyTotal(pieces) : _moneySentence(pieces));
          return;
        }
      }
      if (_moneyFramesLeft == 0) {
        _moneyResults = [];
        _speak('Not sure. Show one note at a time, or spread the coins on your hand');
      }
    } catch (e) {
      debugPrint('Money model error: $e');
      _moneyReady = false;
      _moneyFramesLeft = 0;
      _moneyResults = [];
      _speak('Money reading failed');
    }
  }

  /// If two boxes cover the same place (one coin read as 2 values), keep only the stronger one.
  List<Detection> _oneBoxPerItem(List<Detection> found) {
    final sorted = [...found]..sort((a, b) => b.score.compareTo(a.score));
    final kept = <Detection>[];
    for (final d in sorted) {
      final overlaps = kept.any((k) {
        final w = (d.right < k.right ? d.right : k.right) - (d.left > k.left ? d.left : k.left);
        final h = (d.bottom < k.bottom ? d.bottom : k.bottom) - (d.top > k.top ? d.top : k.top);
        if (w <= 0 || h <= 0) return false;
        final inter = w * h;
        final small = (d.width * d.height < k.width * k.height) ? d.width * d.height : k.width * k.height;
        return small > 0 && inter / small > 0.6; // mostly inside each other = same item
      });
      if (!overlaps) kept.add(d);
    }
    return kept;
  }

  /// Two presses -> "Total 20 dinars and 50 piasters".
  String _moneyTotal(List<String> labels) {
    final total = labels.fold<int>(0, (sum, l) => sum + (_moneyValue[l] ?? 0));
    final dinars = total ~/ 100, piasters = total % 100;
    final text = [
      if (dinars > 0) '$dinars ${dinars == 1 ? 'dinar' : 'dinars'}',
      if (piasters > 0) '$piasters piasters',
    ].join(' and ');
    // Coins face down (5 or 10 piasters) have no known value: say so instead of guessing.
    final down = labels.where((l) => !_moneyValue.containsKey(l)).length;
    if (down == 0) return 'Total $text';
    final coins = down == 1 ? 'one small coin is' : '$down small coins are';
    if (total == 0) return 'Not sure, $coins face down. Turn them over';
    return 'Total $text, plus $coins face down. Turn them over';
  }

  /// One press, one item   -> "Ten dinars".
  /// One press, many items -> "3 pieces. 2 times Ten dinars, Half dinar".
  String _moneySentence(List<String> labels) {
    if (labels.length == 1) {
      if (labels.first == 'small coin back') return 'Small coin, 5 or 10 piasters. Turn it over';
      return _moneyWords[labels.first] ?? labels.first;
    }
    final counts = <String, int>{};
    for (final l in labels) {
      counts[l] = (counts[l] ?? 0) + 1;
    }
    final order = counts.keys.toList()
      ..sort((a, b) => (_moneyValue[b] ?? 0).compareTo(_moneyValue[a] ?? 0)); // big values first
    final parts = order.map((l) {
      final word = _moneyWords[l] ?? l;
      return counts[l] == 1 ? word : '${counts[l]} times $word';
    }).join(', ');
    return '${labels.length} pieces. $parts';
  }

  // ---------- Room number (added) ----------
  /// Short press: take a full photo and read the room number from it.
  /// If the photo can't be taken while the stream runs, the next live frames are read instead.
  Future<void> _readRoom() async {
    final c = _controller;
    if (_roomBusy || c == null) return;
    _roomBusy = true;
    _speak('Reading room number');
    try {
      final number = await _room.readFromPhoto(c);
      _sayRoom(number);
      _roomBusy = false;
    } catch (e) {
      debugPrint('Room photo failed, reading live frames instead: $e');
      _roomFrameTries = 3; // _checkRoomFrame finishes the job; _roomBusy stays true until then
    }
  }

  /// Backup path: reads up to 3 live frames, stops at the first room number found.
  void _checkRoomFrame(CameraImage image) {
    if (_roomFrameTries <= 0 || _roomFrameReading) return;
    _roomFrameReading = true;
    _roomFrameTries--;
    try {
      _room
          .readFromFrame(image, _controller!.description.sensorOrientation)
          .then((number) {
        _roomFrameReading = false;
        if (number != null || _roomFrameTries <= 0) {
          _roomFrameTries = 0;
          _roomBusy = false;
          _sayRoom(number);
        }
      }).catchError((e) {
        _roomFailed(e);
      });
    } catch (e) {
      _roomFailed(e);
    }
  }

  void _roomFailed(Object e) {
    debugPrint('Room number error: $e');
    _roomFrameReading = false;
    _roomFrameTries = 0;
    _roomBusy = false;
    _speak('Room number reading failed');
  }

  void _sayRoom(String? number) {
    _speak(number != null
        ? RoomReader.spoken(number)
        : 'No room number found. Step back and face the sign');
  }

  // ---------- Volume keys ----------
  Future<void> _onKey(MethodCall call) async {
    if (call.method == 'volumeUpLong') {
      _describeObjects();
    } else if (call.method == 'volumeUpDouble') {
      _startChairSearch();
    } else if (call.method == 'volumeDownShort') {
      _startMoneyCheck();
    } else if (call.method == 'volumeDownDouble') {
      _startMoneyCheck(totalOnly: true);
    } else if (call.method == 'volumeUpShort') {
      _readRoom();
    }
  }

  /// Says every object currently seen, grouped by name and direction.
  void _describeObjects() {
    final results = [..._results, ..._stairsResults, ..._campusResults];
    if (results.isEmpty) {
      _speak("I don't see any objects");
      return;
    }
    final groups = <String, int>{};
    for (final d in results) {
      final estimate = estimateForObject(d, _distances, DateTime.now());
      final meters = estimate == null ? '' : ', about ${estimate.meters.toStringAsFixed(1)} meters';
      final key = '${d.label}|${d.direction}$meters';
      groups[key] = (groups[key] ?? 0) + 1;
    }
    final phrases = groups.entries.map((e) {
      final parts = e.key.split('|');
      final label = parts[0];
      final detail = parts[1];
      final comma = detail.indexOf(',');
      final direction = comma < 0 ? detail : detail.substring(0, comma);
      final meters = comma < 0 ? '' : detail.substring(comma);
      final plural = label == 'person'
          ? 'people'
          : label == 'bookshelf'
              ? 'bookshelves'
              : label.endsWith('s')
                  ? label // stairs
                  : '${label}s';
      final name = e.value > 1 ? '${e.value} $plural' : label;
      final where = direction == 'left'
          ? 'on your left'
          : direction == 'right'
              ? 'on your right'
              : 'ahead';
      return '$name $where$meters';
    });
    _speak(phrases.join(', '));
  }

  // ---------- Speech priority (added) ----------
  // Safety messages (stairs, handrail) are "urgent":
  //  - an urgent message stops anything else at once and is said first;
  //  - nothing cuts an urgent message: other messages wait and are said right after it;
  //  - a normal message that was cut by an urgent one is said again after it
  //    (so the user does not lose the money value or the room number).
  // Normal messages still replace each other as before (the newest answer wins).
  bool _urgentSpeaking = false;
  DateTime _urgentStarted = DateTime.fromMillisecondsSinceEpoch(0);
  String? _normalSpeaking;              // normal message being said now (null = none)
  final List<_Say> _afterUrgent = [];   // said when the urgent message ends (max 3)
  static const _urgentMaxTime = Duration(seconds: 8); // if the engine never reports the end

  Future<void> _speak(String text, {bool urgent = false}) async {
    try {
      final now = DateTime.now();
      if (_urgentSpeaking && now.difference(_urgentStarted) > _urgentMaxTime) {
        _urgentSpeaking = false; // safety net: never block speech forever
      }
      if (_urgentSpeaking) {
        // never cut a safety message: say this one right after it
        _afterUrgent.removeWhere((m) => m.text == text);
        if (urgent) {
          _afterUrgent.insert(0, _Say(text, true));
        } else {
          _afterUrgent.add(_Say(text, false));
        }
        while (_afterUrgent.length > 3) {
          _afterUrgent.removeLast();
        }
        return;
      }
      if (urgent) {
        final cut = _normalSpeaking;
        if (cut != null) _afterUrgent.add(_Say(cut, false)); // repeat it after the warning
        _urgentSpeaking = true;
        _urgentStarted = now;
        _normalSpeaking = null;
      } else {
        _normalSpeaking = text;
      }
      await _tts.stop();
      await _tts.speak(text);
    } catch (e) {
      debugPrint('Speech error: $e');
      _urgentSpeaking = false;
      _normalSpeaking = null;
    }
  }

  void _onSpeechDone() {
    _normalSpeaking = null;
    if (!_urgentSpeaking) return;
    _urgentSpeaking = false;
    if (_afterUrgent.isNotEmpty) {
      final next = _afterUrgent.removeAt(0);
      _speak(next.text, urgent: next.urgent);
    }
  }

  @override
  void dispose() {
    ++_session;
    _keys.setMethodCallHandler(null);
    _http.close();
    _controller?.stopImageStream();
    _controller?.dispose();
    if (_modelReady) _detector.close();
    _campus.close();
    _helper.close();
    _stairsDir.close();
    _room.close();
    _money.close();
    _tts.stop();
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            if (c != null && c.value.isInitialized)
              Center(
                child: AspectRatio(
                  aspectRatio: 1 / c.value.aspectRatio,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CameraPreview(c),
                      CustomPaint(painter: OverlayPainter([..._results, ..._stairsResults, ..._campusResults], _distances)),
                      CustomPaint(painter: OverlayPainter([..._handrailResults, ..._moneyResults], const [], showDistance: false)),
                    ],
                  ),
                ),
              ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                color: const Color(0xCC0F1B3D),
                padding: const EdgeInsets.fromLTRB(12, 12, 56, 12),
                // Hidden from TalkBack: it changes many times per second (team info only).
                child: ExcludeSemantics(
                  child: Text(
                    _colabWarning == null ? _status : '$_status\n$_colabWarning',
                    style: const TextStyle(color: Colors.white, fontSize: 16),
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
                tooltip: 'Connect distance server',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One message waiting to be spoken (speech priority).
class _Say {
  final String text;
  final bool urgent;
  const _Say(this.text, this.urgent);
}
), '');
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
      throw const FormatException('Paste only the HTTPS base URL of the distance server.');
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

  /// Campus model runs on every 3rd frame: stairs + 8 campus objects.
  /// Any error turns this check off; the rest of the app keeps working.
  List<Detection> _checkStairs(CameraImage image) {
    if (!_stairsReady) return const [];
    _frameCount++;
    if (_frameCount % 3 != 1) return const [];
    try {
      final all = _campus.detect(image, _controller!.description.sensorOrientation);
      _stairsResults = all.where((d) => d.label == 'stairs').toList();
      _campusResults = all.where((d) => d.label != 'stairs').toList();
      // direction model: when campus9 sees stairs, and during the tilt check (then it also
      // looks for stairs by itself). Run once per check.
      final tilting = _railCheckUntil != null;
      final dir = (_stairsResults.isNotEmpty || tilting) ? _direction(image) : null;
      _vote(_dirVotes, _stairsResults.isNotEmpty ? dir : null);
      if (tilting) _vote(_railDirVotes, dir);
      final message = _withDirection(_stairsAlert.update(_stairsResults, DateTime.now()), _dirVotes);
      final say = _withHandrail(image, message);
      if (say != null) _speak(say, urgent: true); // stairs / handrail = safety: goes first
      return all;
    } catch (e) {
      _stairsReady = false;
      _stairsResults = [];
      _campusResults = [];
      debugPrint('Campus model error: $e');
      return const [];
    }
  }

  // ---------- Handrail (added) ----------
  /// While stairs are around, looks for the handrail (helper model, at most once a second)
  /// and says it once: "Stairs ahead, handrail on your right" or later "Handrail on your right".
  String? _withHandrail(CameraImage image, String? stairsMessage) {
    // After an early handrail warning the user tilts the phone down for 6 s:
    // stairs found -> "Yes, stairs ahead"; nothing found -> "No stairs seen".
    final until = _railCheckUntil;
    if (until != null) {
      final dir = _agreed(_railDirVotes);
      if (stairsMessage == null && dir != null) stairsMessage = 'Stairs going $dir ahead';
      if (stairsMessage != null) {
        _railCheckUntil = null;
        stairsMessage = 'Yes, ${stairsMessage[0].toLowerCase()}${stairsMessage.substring(1)}';
      } else if (DateTime.now().isAfter(until)) {
        _railCheckUntil = null;
        if (!_stairsAlert.active) return 'No stairs seen. Still, walk carefully';
      }
    }
    if (!_helperReady) return stairsMessage;
    if (!_stairsAlert.active) {
      _handrailSaid = false;
      return stairsMessage ?? _earlyHandrail(image);
    }
    // stairs are around: no early warning needed, and none right after the stairs end
    _railWarned = true;
    _railLastSeen = DateTime.now();
    if (_handrailSaid) return stairsMessage;
    final now = DateTime.now();
    final last = _lastHandrailCheck;
    if (stairsMessage == null && last != null && now.difference(last) < const Duration(seconds: 1)) {
      return null;
    }
    _lastHandrailCheck = now;
    try {
      final rails = _helper.detect(image, _controller!.description.sensorOrientation);
      _handrailResults = rails;
      if (rails.isEmpty) return stairsMessage;
      _handrailSaid = true;
      final best = rails.reduce((a, b) => a.score >= b.score ? a : b);
      final where = best.direction == 'left'
          ? 'on your left'
          : best.direction == 'right'
              ? 'on your right'
              : 'ahead';
      return stairsMessage == null ? 'Handrail $where' : '$stairsMessage, handrail $where';
    } catch (e) {
      debugPrint('Helper model error: $e');
      _helperReady = false;
      _handrailResults = [];
      return stairsMessage;
    }
  }

  /// No stairs seen: check for a handrail once a second. Seen (score 0.6+) in 2 of the
  /// last 3 checks -> warn once. Warn again only after no handrail for 8 seconds.
  String? _earlyHandrail(CameraImage image) {
    final now = DateTime.now();
    final last = _lastHandrailCheck;
    if (last != null && now.difference(last) < const Duration(seconds: 1)) return null;
    _lastHandrailCheck = now;
    try {
      final rails = _helper
          .detect(image, _controller!.description.sensorOrientation)
          .where((d) => d.score >= _railEarlyScore)
          .toList();
      _handrailResults = rails;
      _railHistory.add(rails.isNotEmpty);
      if (_railHistory.length > 3) _railHistory.removeAt(0);
      if (rails.isNotEmpty) _railLastSeen = now;
      _vote(_railDirVotes, rails.isNotEmpty ? _direction(image) : null);

      if (_railWarned) {
        final seen = _railLastSeen;
        if (seen == null || now.difference(seen) > _railForget) _railWarned = false;
        return null;
      }
      if (rails.isEmpty || _railHistory.where((x) => x).length < 2) return null;
      _railWarned = true;
      final best = rails.reduce((a, b) => a.score >= b.score ? a : b);
      final where = best.direction == 'left'
          ? 'on your left'
          : best.direction == 'right'
              ? 'on your right'
              : 'ahead';
      // The direction model already sees the stairs: no need to tilt the phone.
      final dir = _agreed(_railDirVotes);
      if (dir != null) return 'Stairs going $dir ahead, handrail $where';
      _railDirVotes.clear();
      _railCheckUntil = now.add(_railCheckTime);
      return 'Careful, handrail $where, stairs may be near. Tilt the phone down to check';
    } catch (e) {
      debugPrint('Helper model error: $e');
      _helperReady = false;
      _handrailResults = [];
      return null;
    }
  }

  // ---------- Stairs direction helpers (added) ----------
  /// 'up', 'down' or null (no stairs, or score under 0.5). Any error turns the model off.
  String? _direction(CameraImage image) {
    if (!_dirReady) return null;
    try {
      final found = _stairsDir.detect(image, _controller!.description.sensorOrientation);
      if (found.isEmpty) return null;
      final best = found.reduce((a, b) => a.score >= b.score ? a : b);
      return best.label == 'stairs down' ? 'down' : 'up';
    } catch (e) {
      debugPrint('Stairs direction model error: $e');
      _dirReady = false;
      return null;
    }
  }

  void _vote(List<String?> votes, String? value) {
    votes.add(value);
    if (votes.length > 3) votes.removeAt(0);
  }

  /// The direction seen in 2 of the last 3 checks, or null.
  String? _agreed(List<String?> votes) {
    for (final d in const ['up', 'down']) {
      if (votes.where((v) => v == d).length >= 2) return d;
    }
    return null;
  }

  /// "Stairs ahead" -> "Stairs going down ahead" when the direction is sure.
  String? _withDirection(String? message, List<String?> votes) {
    final dir = _agreed(votes);
    if (message == null || dir == null || !message.startsWith('Stairs ')) return message;
    return 'Stairs going $dir ${message.substring(7)}';
  }

  // ---------- COCO clean-up (added) ----------
  /// The general COCO model does not know our campus objects, so it gives them the closest
  /// COCO name: a handrail -> "bench", a bookshelf -> "refrigerator".
  /// 1) If a COCO box sits on a campus9 / handrail box, the campus name wins (COCO box removed).
  /// 2) "bench" and "refrigerator" are rare on campus and are the usual wrong names,
  ///    so they need a higher score (0.7), and "bench" is not said at all while stairs are around.
  static const _cocoStrict = {'bench', 'refrigerator'};
  List<Detection> _cleanCoco(List<Detection> coco) {
    try {
      final ours = [..._stairsResults, ..._campusResults, ..._handrailResults];
      return coco.where((d) {
        if (ours.any((o) => _sameThing(d, o))) return false;
        if (_cocoStrict.contains(d.label) && d.score < 0.7) return false;
        if (d.label == 'bench' && _stairsAlert.active) return false;
        return true;
      }).toList();
    } catch (e) {
      debugPrint('COCO clean-up error: $e');
      return coco; // if anything goes wrong, keep the old behaviour
    }
  }

  /// true when most of the smaller box is inside the other one.
  bool _sameThing(Detection a, Detection b) {
    final w = (a.right < b.right ? a.right : b.right) - (a.left > b.left ? a.left : b.left);
    final h = (a.bottom < b.bottom ? a.bottom : b.bottom) - (a.top > b.top ? a.top : b.top);
    if (w <= 0 || h <= 0) return false;
    final small = (a.width * a.height < b.width * b.height) ? a.width * a.height : b.width * b.height;
    return small > 0 && (w * h) / small > 0.5;
  }

  // ---------- Empty chair (added, no new model) ----------
  /// Volume Up twice: looks at the next 5 frames of the COCO model.
  /// A chair is "taken" when a person box covers a good part of it, otherwise it is empty.
  int _chairFramesLeft = 0;
  int _bestEmpty = 0, _chairsSeen = 0;
  Detection? _nearestEmpty;

  void _startChairSearch() {
    if (_chairFramesLeft > 0) return; // already searching
    _chairFramesLeft = 5;
    _bestEmpty = 0;
    _chairsSeen = 0;
    _nearestEmpty = null;
    _speak('Looking for an empty chair');
  }

  void _checkChair(List<Detection> coco) {
    if (_chairFramesLeft <= 0) return;
    _chairFramesLeft--;
    try {
      final clean = _cleanCoco(coco);
      final chairs = clean.where((d) => d.label == 'chair' || d.label == 'couch').toList();
      final people = clean.where((d) => d.label == 'person').toList();
      final empty = chairs.where((c) => !people.any((p) => _personOnChair(p, c))).toList();
      if (chairs.length > _chairsSeen) _chairsSeen = chairs.length;
      if (empty.length > _bestEmpty || (empty.isNotEmpty && _nearestEmpty == null)) {
        _bestEmpty = empty.length;
        // the biggest box is the closest chair
        _nearestEmpty = empty.reduce((a, b) => a.width * a.height >= b.width * b.height ? a : b);
      }
      if (_chairFramesLeft > 0) return;
      final near = _nearestEmpty;
      if (near != null) {
        final where = near.direction == 'ahead' ? 'ahead' : 'on your ${near.direction}';
        _speak(_bestEmpty == 1
            ? 'Empty chair $where'
            : '$_bestEmpty empty chairs, the closest one $where');
      } else if (_chairsSeen > 0) {
        _speak('All chairs here are taken');
      } else {
        _speak('No chairs seen. Turn slowly and try again');
      }
    } catch (e) {
      debugPrint('Empty chair error: $e');
      _chairFramesLeft = 0;
      _speak('Chair search failed');
    }
  }

  /// A person sits on a chair when the person box covers 30% or more of the chair box.
  bool _personOnChair(Detection p, Detection c) {
    final w = (p.right < c.right ? p.right : c.right) - (p.left > c.left ? p.left : c.left);
    final h = (p.bottom < c.bottom ? p.bottom : c.bottom) - (p.top > c.top ? p.top : c.top);
    if (w <= 0 || h <= 0) return false;
    final chairArea = c.width * c.height;
    return chairArea > 0 && (w * h) / chairArea >= 0.3;
  }

  // ---------- Money (added) ----------
  /// Volume Down: check the next 6 frames for a banknote or coin.
  void _startMoneyCheck({bool totalOnly = false}) {
    if (!_moneyReady) {
      _speak('Money reading is not available');
      return;
    }
    if (_moneyFramesLeft > 0) return; // already checking
    _moneyVotes.clear();
    _moneyTotalOnly = totalOnly;
    _moneyFramesLeft = 6;
    _speak('Checking money');
  }

  void _checkMoney(CameraImage image) {
    if (_moneyFramesLeft <= 0) return;
    _moneyFramesLeft--;
    try {
      final found = _money.detect(image, _controller!.description.sensorOrientation);
      final items = _oneBoxPerItem(found);
      _moneyResults = items;
      // The same note/coin seen as 2 values in one frame -> keep the stronger one (done above).
      final labels = items.map((d) => d.label).toList()..sort();
      _moneyVotes.add(labels.isEmpty ? null : labels.join('|'));
      final last3 = _moneyVotes.length > 3 ? _moneyVotes.sublist(_moneyVotes.length - 3) : _moneyVotes;
      for (final seen in last3.whereType<String>().toSet()) {
        if (last3.where((v) => v == seen).length >= 2) {
          _moneyFramesLeft = 0;
          _moneyResults = [];
          final pieces = seen.split('|');
          _speak(_moneyTotalOnly ? _moneyTotal(pieces) : _moneySentence(pieces));
          return;
        }
      }
      if (_moneyFramesLeft == 0) {
        _moneyResults = [];
        _speak('Not sure. Show one note at a time, or spread the coins on your hand');
      }
    } catch (e) {
      debugPrint('Money model error: $e');
      _moneyReady = false;
      _moneyFramesLeft = 0;
      _moneyResults = [];
      _speak('Money reading failed');
    }
  }

  /// If two boxes cover the same place (one coin read as 2 values), keep only the stronger one.
  List<Detection> _oneBoxPerItem(List<Detection> found) {
    final sorted = [...found]..sort((a, b) => b.score.compareTo(a.score));
    final kept = <Detection>[];
    for (final d in sorted) {
      final overlaps = kept.any((k) {
        final w = (d.right < k.right ? d.right : k.right) - (d.left > k.left ? d.left : k.left);
        final h = (d.bottom < k.bottom ? d.bottom : k.bottom) - (d.top > k.top ? d.top : k.top);
        if (w <= 0 || h <= 0) return false;
        final inter = w * h;
        final small = (d.width * d.height < k.width * k.height) ? d.width * d.height : k.width * k.height;
        return small > 0 && inter / small > 0.6; // mostly inside each other = same item
      });
      if (!overlaps) kept.add(d);
    }
    return kept;
  }

  /// Two presses -> "Total 20 dinars and 50 piasters".
  String _moneyTotal(List<String> labels) {
    final total = labels.fold<int>(0, (sum, l) => sum + (_moneyValue[l] ?? 0));
    final dinars = total ~/ 100, piasters = total % 100;
    final text = [
      if (dinars > 0) '$dinars ${dinars == 1 ? 'dinar' : 'dinars'}',
      if (piasters > 0) '$piasters piasters',
    ].join(' and ');
    // Coins face down (5 or 10 piasters) have no known value: say so instead of guessing.
    final down = labels.where((l) => !_moneyValue.containsKey(l)).length;
    if (down == 0) return 'Total $text';
    final coins = down == 1 ? 'one small coin is' : '$down small coins are';
    if (total == 0) return 'Not sure, $coins face down. Turn them over';
    return 'Total $text, plus $coins face down. Turn them over';
  }

  /// One press, one item   -> "Ten dinars".
  /// One press, many items -> "3 pieces. 2 times Ten dinars, Half dinar".
  String _moneySentence(List<String> labels) {
    if (labels.length == 1) {
      if (labels.first == 'small coin back') return 'Small coin, 5 or 10 piasters. Turn it over';
      return _moneyWords[labels.first] ?? labels.first;
    }
    final counts = <String, int>{};
    for (final l in labels) {
      counts[l] = (counts[l] ?? 0) + 1;
    }
    final order = counts.keys.toList()
      ..sort((a, b) => (_moneyValue[b] ?? 0).compareTo(_moneyValue[a] ?? 0)); // big values first
    final parts = order.map((l) {
      final word = _moneyWords[l] ?? l;
      return counts[l] == 1 ? word : '${counts[l]} times $word';
    }).join(', ');
    return '${labels.length} pieces. $parts';
  }

  // ---------- Room number (added) ----------
  /// Short press: take a full photo and read the room number from it.
  /// If the photo can't be taken while the stream runs, the next live frames are read instead.
  Future<void> _readRoom() async {
    final c = _controller;
    if (_roomBusy || c == null) return;
    _roomBusy = true;
    _speak('Reading room number');
    try {
      final number = await _room.readFromPhoto(c);
      _sayRoom(number);
      _roomBusy = false;
    } catch (e) {
      debugPrint('Room photo failed, reading live frames instead: $e');
      _roomFrameTries = 3; // _checkRoomFrame finishes the job; _roomBusy stays true until then
    }
  }

  /// Backup path: reads up to 3 live frames, stops at the first room number found.
  void _checkRoomFrame(CameraImage image) {
    if (_roomFrameTries <= 0 || _roomFrameReading) return;
    _roomFrameReading = true;
    _roomFrameTries--;
    try {
      _room
          .readFromFrame(image, _controller!.description.sensorOrientation)
          .then((number) {
        _roomFrameReading = false;
        if (number != null || _roomFrameTries <= 0) {
          _roomFrameTries = 0;
          _roomBusy = false;
          _sayRoom(number);
        }
      }).catchError((e) {
        _roomFailed(e);
      });
    } catch (e) {
      _roomFailed(e);
    }
  }

  void _roomFailed(Object e) {
    debugPrint('Room number error: $e');
    _roomFrameReading = false;
    _roomFrameTries = 0;
    _roomBusy = false;
    _speak('Room number reading failed');
  }

  void _sayRoom(String? number) {
    _speak(number != null
        ? RoomReader.spoken(number)
        : 'No room number found. Step back and face the sign');
  }

  // ---------- Volume keys ----------
  Future<void> _onKey(MethodCall call) async {
    if (call.method == 'volumeUpLong') {
      _describeObjects();
    } else if (call.method == 'volumeUpDouble') {
      _startChairSearch();
    } else if (call.method == 'volumeDownShort') {
      _startMoneyCheck();
    } else if (call.method == 'volumeDownDouble') {
      _startMoneyCheck(totalOnly: true);
    } else if (call.method == 'volumeUpShort') {
      _readRoom();
    }
  }

  /// Says every object currently seen, grouped by name and direction.
  void _describeObjects() {
    final results = [..._results, ..._stairsResults, ..._campusResults];
    if (results.isEmpty) {
      _speak("I don't see any objects");
      return;
    }
    final groups = <String, int>{};
    for (final d in results) {
      final key = '${d.label}|${d.direction}';
      groups[key] = (groups[key] ?? 0) + 1;
    }
    final phrases = groups.entries.map((e) {
      final parts = e.key.split('|');
      final label = parts[0], direction = parts[1];
      final plural = label == 'person'
          ? 'people'
          : label == 'bookshelf'
              ? 'bookshelves'
              : label.endsWith('s')
                  ? label // stairs
                  : '${label}s';
      final name = e.value > 1 ? '${e.value} $plural' : label;
      final where = direction == 'left'
          ? 'on your left'
          : direction == 'right'
              ? 'on your right'
              : 'ahead';
      return '$name $where';
    });
    _speak(phrases.join(', '));
  }

  // ---------- Speech priority (added) ----------
  // Safety messages (stairs, handrail) are "urgent":
  //  - an urgent message stops anything else at once and is said first;
  //  - nothing cuts an urgent message: other messages wait and are said right after it;
  //  - a normal message that was cut by an urgent one is said again after it
  //    (so the user does not lose the money value or the room number).
  // Normal messages still replace each other as before (the newest answer wins).
  bool _urgentSpeaking = false;
  DateTime _urgentStarted = DateTime.fromMillisecondsSinceEpoch(0);
  String? _normalSpeaking;              // normal message being said now (null = none)
  final List<_Say> _afterUrgent = [];   // said when the urgent message ends (max 3)
  static const _urgentMaxTime = Duration(seconds: 8); // if the engine never reports the end

  Future<void> _speak(String text, {bool urgent = false}) async {
    try {
      final now = DateTime.now();
      if (_urgentSpeaking && now.difference(_urgentStarted) > _urgentMaxTime) {
        _urgentSpeaking = false; // safety net: never block speech forever
      }
      if (_urgentSpeaking) {
        // never cut a safety message: say this one right after it
        _afterUrgent.removeWhere((m) => m.text == text);
        if (urgent) {
          _afterUrgent.insert(0, _Say(text, true));
        } else {
          _afterUrgent.add(_Say(text, false));
        }
        while (_afterUrgent.length > 3) {
          _afterUrgent.removeLast();
        }
        return;
      }
      if (urgent) {
        final cut = _normalSpeaking;
        if (cut != null) _afterUrgent.add(_Say(cut, false)); // repeat it after the warning
        _urgentSpeaking = true;
        _urgentStarted = now;
        _normalSpeaking = null;
      } else {
        _normalSpeaking = text;
      }
      await _tts.stop();
      await _tts.speak(text);
    } catch (e) {
      debugPrint('Speech error: $e');
      _urgentSpeaking = false;
      _normalSpeaking = null;
    }
  }

  void _onSpeechDone() {
    _normalSpeaking = null;
    if (!_urgentSpeaking) return;
    _urgentSpeaking = false;
    if (_afterUrgent.isNotEmpty) {
      final next = _afterUrgent.removeAt(0);
      _speak(next.text, urgent: next.urgent);
    }
  }

  @override
  void dispose() {
    _controller?.stopImageStream();
    _controller?.dispose();
    _detector.close();
    _campus.close();
    _helper.close();
    _stairsDir.close();
    _room.close();
    _money.close();
    _tts.stop();
    WakelockPlus.disable();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            if (c != null && c.value.isInitialized)
              Center(
                child: AspectRatio(
                  aspectRatio: 1 / c.value.aspectRatio,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CameraPreview(c),
                      CustomPaint(painter: OverlayPainter(_results)),
                      CustomPaint(painter: OverlayPainter(_stairsResults)),
                      CustomPaint(painter: OverlayPainter(_campusResults)),
                      CustomPaint(painter: OverlayPainter(_handrailResults)),
                      CustomPaint(painter: OverlayPainter(_moneyResults)),
                    ],
                  ),
                ),
              ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                color: const Color(0xCC0F1B3D),
                padding: const EdgeInsets.all(12),
                // Hidden from TalkBack: it changes many times per second (team info only).
                child: ExcludeSemantics(
                  child: Text(
                    _status,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One message waiting to be spoken (speech priority).
class _Say {
  final String text;
  final bool urgent;
  const _Say(this.text, this.urgent);
}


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
                'permanent Render HTTPS URL for distance estimates.'),
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              enabled: !_connecting,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Colab HTTPS URL',
                hintText: 'https://basirati.onrender.com',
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
