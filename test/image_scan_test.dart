import 'dart:io';
import 'dart:math' show Point;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as imglib;
import 'package:passport_scanner/passport_scanner.dart';
import 'package:passport_scanner/src/mrz_line_image.dart';
import 'package:passport_scanner/src/mrz_reader.dart';
import 'package:passport_scanner/src/scan_geometry.dart';

import 'passport_edges_test.dart' show Scene, rotatedPage;

const _line1 = 'P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<';
const _line2 = 'L898902C36UTO7408122F1204159ZE184226B<<<<<10';

/// Shapes [lines] the way the ML Kit plugin hands recognized text back: one
/// block, one line per entry. Only `text` matters to the reading pipeline,
/// but every key the deserializer reads has to be present. [points] gives
/// each line its corner points, which the page crop needs.
Map<String, dynamic> _recognizedText(
  List<String> lines, {
  List<List<Point<double>>>? points,
}) {
  const rect = {'left': 0, 'top': 0, 'right': 100, 'bottom': 20};
  return {
    'text': lines.join('\n'),
    'blocks': [
      {
        'text': lines.join('\n'),
        'rect': rect,
        'recognizedLanguages': <String>[],
        'points': <Map<String, int>>[],
        'lines': [
          for (var i = 0; i < lines.length; i++)
            {
              'text': lines[i],
              'rect': rect,
              'recognizedLanguages': <String>[],
              'points': [
                if (points != null)
                  for (final p in points[i])
                    {'x': p.x.round(), 'y': p.y.round()},
              ],
              'elements': <Map<String, dynamic>>[],
            },
        ],
      },
    ],
  };
}

/// Stands in for Tesseract: answers [text] for whatever lines it is shown.
class _FakeLineReader implements MrzLineReader {
  _FakeLineReader(this.text, {this.ready = true});

  final List<String>? text;
  final bool ready;
  final seen = <List<GrayImage>>[];
  bool disposed = false;

  @override
  Future<bool> ensureReady() async => ready;

  @override
  Future<List<String>?> readLines(List<GrayImage> lines) async {
    seen.add(lines);
    return text;
  }

  @override
  Future<void> dispose() async => disposed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const recognizer = MethodChannel('google_mlkit_text_recognizer');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory workDir;

  /// Text the fake recognizer returns, one entry per call, so a test can make
  /// the first orientation fail and a later one succeed.
  late List<List<String>> responses;

  /// Corner points for the lines of the first response, when a test needs
  /// the page crop to find the MRZ.
  List<List<Point<double>>>? points;
  late int calls;

  setUp(() async {
    workDir = await Directory.systemTemp.createTemp('passport_scan_test');
    responses = [];
    points = null;
    calls = 0;

    messenger.setMockMethodCallHandler(recognizer, (call) async {
      if (call.method != 'vision#startTextRecognizer') return null;
      final lines = calls < responses.length
          ? responses[calls]
          : const <String>[];
      final withPoints = calls == 0 ? points : null;
      calls++;
      return _recognizedText(lines, points: withPoints);
    });
    messenger.setMockMethodCallHandler(
      pathProvider,
      (call) async => workDir.path,
    );
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(recognizer, null);
    messenger.setMockMethodCallHandler(pathProvider, null);
    await workDir.delete(recursive: true);
  });

  /// Writes a real, decodable JPEG so the rotation fallback has something to
  /// work with — its content is irrelevant, the fake recognizer decides what
  /// is "read" from it.
  Future<String> writeImage() async {
    final path = '${workDir.path}/passport.jpg';
    await File(
      path,
    ).writeAsBytes(imglib.encodeJpg(imglib.Image(width: 32, height: 32)));
    return path;
  }

  test('reads a valid MRZ from an image file', () async {
    responses = [
      [_line1, _line2],
    ];
    final scanner = PassportImageScanner();
    final path = await writeImage();

    final scan = await scanner.scanFile(path);
    await scanner.dispose();

    expect(scan.isSuccess, isTrue);
    expect(scan.failure, isNull);
    expect(scan.sourcePath, path);
    // No line geometry from the recognizer: the source image is kept as-is.
    expect(scan.imagePath, path);
    expect(scan.mrzLines, [_line1, _line2]);
    expect(scan.result!.documentNumber, 'L898902C3');
    expect(scan.result!.surnames, 'ERIKSSON');
    expect(calls, 1, reason: 'a first-pass success must not rotate');
  });

  test('crops the page out of the photo when the MRZ is located', () async {
    // A photo of a passport lying askew on a dark table, saved with an EXIF
    // orientation so the stored pixels are on their side.
    final scene = Scene(rotatedPage(240, 330, 400, 5));
    final upright = scene.render();
    final stored = imglib.copyRotate(upright, angle: -90)
      ..exif.imageIfd.orientation = 6; // rotate 90° CW to display
    final path = '${workDir.path}/photo.jpg';
    await File(path).writeAsBytes(imglib.encodeJpg(stored));

    responses = [
      [_line1, _line2],
    ];
    points = scene.mrzLines(); // in the displayed (upright) image

    final scan = await scanPassportImage(path, tryRotations: false);

    expect(scan.isSuccess, isTrue);
    expect(scan.sourcePath, path);
    expect(scan.imagePath, isNot(path));
    expect(scan.imagePath, startsWith(workDir.path));
    final page = imglib.decodeJpg(await File(scan.imagePath!).readAsBytes())!;
    expect(page.width / page.height, closeTo(passportAspectRatio, 0.02));
    expect(page.width, closeTo(400, 6));
    // Paper all the way to the border, MRZ ink near the bottom.
    expect(page.getPixel(0, 0).r, greaterThan(150));
    expect(page.getPixel(page.width - 1, page.height - 1).r, greaterThan(150));
    final mrzRow = ((88 - 5.5 - 1.25) / 88 * page.height).round();
    expect(page.getPixel(page.width ~/ 2, mrzRow).r, lessThan(90));
  });

  test('keeps the source image when the page cannot be found', () async {
    responses = [
      [_line1, _line2],
    ];
    // Corner points describing an MRZ standing on end: not a page.
    points = [
      [
        const Point(10.0, 10.0),
        const Point(14.0, 10.0),
        const Point(14.0, 30.0),
        const Point(10.0, 30.0),
      ],
      [
        const Point(16.0, 10.0),
        const Point(20.0, 10.0),
        const Point(20.0, 30.0),
        const Point(16.0, 30.0),
      ],
    ];
    final path = await writeImage();

    final scan = await scanPassportImage(path, tryRotations: false);

    expect(scan.isSuccess, isTrue);
    expect(scan.imagePath, path);
    // No page was written. (The folder may also hold the Tesseract model,
    // which is installed under the app-support directory — here, workDir.)
    expect(workDir.listSync().whereType<File>().map((e) => e.path), [path]);
  });

  test('restores filler runs that ML Kit collapsed', () async {
    // The specimen with an empty personal number, the way ML Kit returns it:
    // long filler runs shortened and the trailing check digits lost.
    responses = [
      ['P<UTOERIKSSON<<ANNA<MARIA<<<', 'L898902C36UTO7408122F1204159<<<'],
    ];

    final scan = await scanPassportImage(await writeImage());

    expect(scan.isSuccess, isTrue);
    expect(scan.mrzLines, [
      _line1,
      'L898902C36UTO7408122F1204159<<<<<<<<<<<<<<0<',
    ]);
    expect(scan.result!.documentNumber, 'L898902C3');
    expect(scan.result!.givenNames, 'ANNA MARIA');
    expect(scan.result!.personalNumber, '');
  });

  test('corrects look-alike characters before parsing', () async {
    // O/0 and I/1 confusions in the nationality, dates and document number.
    responses = [
      [_line1, 'LB98902C36UTO74O8I22F12O4I59ZE184226B<<<<<10'],
    ];

    final scan = await scanPassportImage(await writeImage());

    expect(scan.isSuccess, isTrue);
    expect(scan.result!.documentNumber, 'L898902C3');
    expect(scan.result!.birthDate, DateTime(1974, 8, 12));
  });

  test(
    'falls back to other orientations when the image reads as-is fails',
    () async {
      responses = [
        const [], // as stored: nothing MRZ-shaped
        [_line1, _line2], // rotated 90°
      ];

      final scan = await scanPassportImage(await writeImage());

      expect(scan.isSuccess, isTrue);
      expect(calls, 2);
    },
  );

  test('reports no MRZ when nothing MRZ-shaped is recognized', () async {
    responses = [
      const ['REPUBLIC OF UTOPIA', 'PASSPORT'],
    ];

    final scan = await scanPassportImage(
      await writeImage(),
      tryRotations: false,
    );

    expect(scan.isSuccess, isFalse);
    expect(scan.failure, PassportScanFailure.noMrzFound);
    expect(scan.mrzLines, isEmpty);
    expect(calls, 1, reason: 'tryRotations: false must not rotate');
  });

  test('reports an invalid MRZ, keeping the lines for diagnostics', () async {
    // Same specimen with a corrupted composite check digit, and no look-alike
    // to arbitrate — nothing can rescue it.
    const broken = 'L898902C36UTO7408122F1204159ZE184226B<<<<<19';
    responses = [
      [_line1, broken],
    ];

    final scan = await scanPassportImage(
      await writeImage(),
      tryRotations: false,
    );

    expect(scan.isSuccess, isFalse);
    expect(scan.failure, PassportScanFailure.invalidMrz);
    expect(scan.mrzLines, [_line1, broken]);
  });

  test('reports an unreadable image for a path that does not exist', () async {
    final scan = await scanPassportImage('${workDir.path}/absent.jpg');

    expect(scan.isSuccess, isFalse);
    expect(scan.failure, PassportScanFailure.unreadableImage);
    expect(calls, 0);
  });

  test('leaves no rotated temporaries behind', () async {
    responses = [const []]; // every orientation fails
    final path = await writeImage();

    await scanPassportImage(path);

    final left = workDir.listSync().map((e) => e.path).toList();
    expect(left, [path]);
  });

  group('with a second recognizer', () {
    // What ML Kit typically gets wrong: the filler after the given names
    // read as K. Every check digit still passes.
    final misread = _line1.replaceFirst('MARIA<', 'MARIAK');

    /// A photo of a passport whose MRZ lines hold glyph-like strokes — the
    /// plain scene draws them as solid bars, which no line cutter would take
    /// for text — with ML Kit reporting [lines] at the right place.
    Future<String> writePhoto(List<String> lines) async {
      final scene = Scene(rotatedPage(240, 330, 400, 3));
      final image = scene.render();
      for (final p in image) {
        if (p.r < 100 && (p.x ~/ 2).isEven) p.setRgb(220, 220, 220);
      }
      final path = '${workDir.path}/photo.jpg';
      await File(path).writeAsBytes(imglib.encodeJpg(image, quality: 95));
      responses = [lines];
      points = scene.mrzLines();
      return path;
    }

    test("uses the second recognizer's reading when it validates", () async {
      final path = await writePhoto([misread, _line2]);
      final reader = _FakeLineReader([_line1, _line2]);
      final scanner = PassportImageScanner(lineReader: reader);

      final scan = await scanner.scanFile(path, tryRotations: false);
      await scanner.dispose();

      expect(scan.isSuccess, isTrue);
      expect(scan.result!.givenNames, 'ANNA MARIA');
      expect(scan.mrzLines, [_line1, _line2]);
      // It was shown two line images, upper first, each a line's worth.
      expect(reader.seen, hasLength(1));
      expect(reader.seen.single, hasLength(2));
      for (final line in reader.seen.single) {
        expect(line.width, greaterThan(1200));
        expect(line.height, inInclusiveRange(60, 160));
      }
      expect(reader.disposed, isTrue);

      final d = scan.diagnostics!;
      expect(d.engine, MrzEngine.tesseract);
      expect(d.mlKitResult!.givenNames, 'ANNA MARIAK');
      expect(d.mlKitLines, [misread, _line2]);
      expect(d.tesseractLines, [_line1, _line2]);
      expect(d.tesseractResult!.givenNames, 'ANNA MARIA');

      // The page is still cut out, from the same decode.
      expect(scan.imagePath, isNot(path));
      final page = imglib.decodeJpg(await File(scan.imagePath!).readAsBytes())!;
      expect(page.width / page.height, closeTo(passportAspectRatio, 0.02));
    });

    test(
      "falls back to ML Kit's reading when the second is rejected",
      () async {
        final path = await writePhoto([_line1, _line2]);
        final reader = _FakeLineReader(['P<UTOERIKSS', 'garbage']);
        final scanner = PassportImageScanner(lineReader: reader);

        final scan = await scanner.scanFile(path, tryRotations: false);
        await scanner.dispose();

        expect(scan.isSuccess, isTrue);
        expect(scan.result!.givenNames, 'ANNA MARIA');
        expect(scan.mrzLines, [_line1, _line2]);
        expect(scan.diagnostics!.engine, MrzEngine.mlKit);
        expect(scan.diagnostics!.tesseractLines, ['P<UTOERIKSS', 'garbage']);
        expect(scan.diagnostics!.tesseractResult, isNull);
        expect(scan.imagePath, isNot(path));
      },
    );

    test('fails when neither reading validates', () async {
      final broken = _line2.replaceFirst('7408122', '7408123');
      final path = await writePhoto([_line1, broken]);
      final scanner = PassportImageScanner(
        lineReader: _FakeLineReader([_line1, broken]),
      );

      final scan = await scanner.scanFile(path, tryRotations: false);
      await scanner.dispose();

      expect(scan.failure, PassportScanFailure.invalidMrz);
      expect(scan.mrzLines, [_line1, broken]);
      expect(scan.diagnostics!.engine, isNull);
    });

    test('is not consulted when switched off', () async {
      final path = await writePhoto([_line1, _line2]);
      final reader = _FakeLineReader([_line1, _line2]);
      final scanner = PassportImageScanner(
        useTesseract: false,
        lineReader: reader,
      );

      final scan = await scanner.scanFile(path, tryRotations: false);
      await scanner.dispose();

      expect(scan.isSuccess, isTrue);
      expect(reader.seen, isEmpty);
      expect(scan.diagnostics!.engine, MrzEngine.mlKit);
      expect(scan.diagnostics!.tesseractLines, isNull);
      expect(scan.imagePath, isNot(path), reason: 'the page is still cropped');
    });

    test('is done without when it cannot be started', () async {
      final path = await writePhoto([misread, _line2]);
      final reader = _FakeLineReader(null, ready: false);
      final scanner = PassportImageScanner(lineReader: reader);

      final scan = await scanner.scanFile(path, tryRotations: false);
      await scanner.dispose();

      expect(scan.isSuccess, isTrue);
      expect(scan.result!.givenNames, 'ANNA MARIAK');
      expect(reader.seen, isEmpty);
      expect(scan.diagnostics!.engine, MrzEngine.mlKit);
    });

    test('is done without when a read fails', () async {
      final path = await writePhoto([_line1, _line2]);
      final scanner = PassportImageScanner(lineReader: _FakeLineReader(null));

      final scan = await scanner.scanFile(path, tryRotations: false);
      await scanner.dispose();

      expect(scan.isSuccess, isTrue);
      expect(scan.diagnostics!.engine, MrzEngine.mlKit);
    });

    test('is not shown lines when the MRZ cannot be located', () async {
      responses = [
        [_line1, _line2],
      ]; // no corner points
      final reader = _FakeLineReader([_line1, _line2]);
      final scanner = PassportImageScanner(lineReader: reader);

      final scan = await scanner.scanFile(
        await writeImage(),
        tryRotations: false,
      );
      await scanner.dispose();

      expect(scan.isSuccess, isTrue);
      expect(reader.seen, isEmpty);
      expect(scan.diagnostics!.engine, MrzEngine.mlKit);
    });
  });
}
