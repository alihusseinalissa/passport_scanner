import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mrz_parser/mrz_parser.dart';
import 'package:path_provider/path_provider.dart';

import 'mrz_line_image.dart';
import 'mrz_postprocess.dart';

/// Which recognizer a result's text came from.
enum MrzEngine {
  /// Tesseract with the OCR-B MRZ model, reading the lines ML Kit located.
  tesseract,

  /// ML Kit's general Latin recognizer.
  mlKit,
}

/// Reads prepared MRZ line images as text.
abstract class MrzLineReader {
  /// Whether the reader can be used; loads it on the first call.
  Future<bool> ensureReady();

  /// The text of each of [lines], or `null` when the reader is unavailable
  /// or failed.
  Future<List<String>?> readLines(List<GrayImage> lines);

  /// Releases what the reader holds.
  Future<void> dispose();
}

/// Reads lines with Tesseract through the plugin's platform channel.
///
/// The native engine and its model are shared by every instance: the first
/// [readLines] loads them, and they are released when the last instance is
/// disposed. On a platform without the native side, or if the model cannot be
/// loaded, [readLines] answers `null` and the caller carries on without it.
class TesseractLineReader implements MrzLineReader {
  TesseractLineReader() {
    _users++;
  }

  static const _channel = MethodChannel('passport_scanner/tesseract');
  static const _asset =
      'packages/passport_scanner/assets/tessdata/mrz.traineddata';
  static const _language = 'mrz';

  static int _users = 0;
  static Future<bool>? _ready;

  bool _disposed = false;

  /// Copies the model out of the asset bundle — Tesseract reads it from a
  /// file — and loads it. Completes with whether the engine is usable.
  static Future<bool> _load() async {
    try {
      final support = await getApplicationSupportDirectory();
      final root = Directory('${support.path}/passport_scanner');
      final model = File('${root.path}/tessdata/$_language.traineddata');
      final data = await rootBundle.load(_asset);
      if (!await model.exists() || await model.length() != data.lengthInBytes) {
        await model.parent.create(recursive: true);
        await model.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
      }
      final ok = await _channel.invokeMethod<bool>('init', {
        'dataPath': root.path,
        'language': _language,
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('Tesseract is unavailable: $e');
      return false;
    }
  }

  @override
  Future<bool> ensureReady() async => !_disposed && await (_ready ??= _load());

  @override
  Future<List<String>?> readLines(List<GrayImage> lines) async {
    if (!await ensureReady()) return null;
    try {
      final texts = await _channel.invokeListMethod<String>('readLines', {
        'lines': [
          for (final line in lines)
            {'bytes': line.bytes, 'width': line.width, 'height': line.height},
        ],
      });
      return texts;
    } catch (e) {
      debugPrint('Tesseract read failed: $e');
      return null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (--_users > 0) return;
    final ready = _ready;
    _ready = null;
    if (ready == null || !await ready) return;
    // Another instance may have been created while the load was awaited;
    // it loads the engine again, which is a no-op while it is still loaded.
    if (_users > 0) return;
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (_) {
      // Nothing to release, then.
    }
  }
}

/// Parses two lines of recognized text the way the scanner parses ML Kit's:
/// shape filter, cleanup, filler restoration, position-aware substitution,
/// then check-digit validation with arbitration. `null` when rejected.
///
/// A line cut from the image often carries one extra character at an end —
/// the page edge read as `I` or `1`. Two repairs are tried when a line is one
/// too long:
///
/// * The lower line without its first or its last character. Its five check
///   digits make a wrong guess all but certain to fail.
/// * The upper line without its first character, only when the character
///   after it is the `P` every passport's MRZ starts with. Nothing is ever
///   dropped from the upper line's end: that line has no check digit, and an
///   extra character inside a name would pass as a different name.
///
/// Returns the result with the two lines it was parsed from.
({MRZResult result, List<String> lines})? parseRecognizedLines(
  List<String> raw,
) {
  final lines = [
    for (final line in raw) cleanup(line.toUpperCase().replaceAll(' ', '')),
  ];
  if (lines.length != 2 || !lines.every(isMrzShaped)) return null;

  var upper = lines[0];
  if (upper.length == td3LineLength + 1 &&
      !upper.startsWith('P') &&
      upper[1] == 'P') {
    upper = upper.substring(1);
  }
  final lower = lines[1];
  final lowers = [
    lower,
    if (lower.length == td3LineLength + 1) ...[
      lower.substring(1),
      lower.substring(0, td3LineLength),
    ],
  ];
  for (final candidate in lowers) {
    final mrz = normalizeTd3(restoreFillers([upper, candidate]));
    final result = parseWithArbitration(mrz);
    if (result != null) return (result: result, lines: mrz);
  }
  return null;
}

/// What one frame or image yielded from each recognizer, and what was made
/// of it. For comparing the two on real documents.
@immutable
class MrzReadDiagnostics {
  const MrzReadDiagnostics({
    required this.mlKitLines,
    required this.mlKitResult,
    required this.tesseractLines,
    required this.tesseractResult,
    required this.engine,
    required this.mlKitTime,
    required this.preparationTime,
    required this.tesseractTime,
    this.preparation,
  });

  /// ML Kit's MRZ lines, as fed to the parser.
  final List<String> mlKitLines;

  /// What ML Kit's lines parsed to, or `null` if they failed validation.
  final MRZResult? mlKitResult;

  /// Tesseract's text for the two lines, as read, or `null` when it did not
  /// run: switched off, unavailable, or the lines could not be cut out.
  final List<String>? tesseractLines;

  /// What Tesseract's lines parsed to, or `null` if they were rejected.
  final MRZResult? tesseractResult;

  /// The recognizer whose result was used, or `null` when this read was not
  /// used at all.
  final MrzEngine? engine;

  /// Time spent in ML Kit.
  final Duration mlKitTime;

  /// Time spent cutting the lines out of the image.
  final Duration preparationTime;

  /// Time spent in Tesseract.
  final Duration tesseractTime;

  /// The part of the camera frame the lines were cut from, with where they
  /// lie in it. Only for recording frames while the reader is being tuned;
  /// `null` for still images and when the lines were not cut out.
  final LinePreparation? preparation;
}

/// Decides, frame after frame, whose result to use.
///
/// Tesseract's wins whenever it validates. ML Kit's is the fallback, but on a
/// live feed not at once: its typical error — a filler after a name read as
/// `K` — passes every check digit, so taking it the moment Tesseract stumbles
/// on one frame would let through the very error Tesseract is there to stop.
/// The fallback opens only once Tesseract has been tried and rejected on
/// [patience] reads in a row.
class EngineArbiter {
  /// With [patience] 1 the fallback is immediate, as for a still image,
  /// which gets no second read.
  EngineArbiter({this.patience = 4}) : assert(patience >= 1);

  /// Consecutive rejected Tesseract reads after which ML Kit's is used.
  final int patience;

  int _rejections = 0;

  /// The result to use for a read, and where it came from.
  ///
  /// [tesseractAvailable] is `false` when Tesseract is switched off or its
  /// engine could not be started; ML Kit then decides alone. A read on which
  /// Tesseract was available but produced nothing — the lines could not be
  /// located or cut out — counts as a rejection.
  ({MRZResult? result, MrzEngine? engine}) choose({
    required MRZResult? tesseract,
    required MRZResult? mlKit,
    required bool tesseractAvailable,
  }) {
    if (!tesseractAvailable) {
      return (result: mlKit, engine: mlKit == null ? null : MrzEngine.mlKit);
    }
    if (tesseract != null) {
      _rejections = 0;
      return (result: tesseract, engine: MrzEngine.tesseract);
    }
    _rejections++;
    if (mlKit != null && _rejections >= patience) {
      return (result: mlKit, engine: MrzEngine.mlKit);
    }
    return (result: null, engine: null);
  }

  /// Forgets the rejections so far; called when the MRZ leaves the frame.
  void reset() => _rejections = 0;
}
