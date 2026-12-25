// Runs on a device, emulator or simulator:
//
//   flutter test integration_test/tesseract_test.dart -d <device>
//
// Checks that the native Tesseract engine loads its model and reads MRZ
// lines, on its own and as part of a still-image scan.
//
// This is a test of the plumbing, not of accuracy. The image is a drawn
// specimen (ICAO's "Utopia" example data), not a real document, and it is set
// in Courier, while the model is trained on OCR-B, the font of a real MRZ. A
// look-alike character or two may therefore come out wrong (`0` for `U`, an
// extra `T`), so the readings are only required to be close to what was
// drawn.
//
// ignore_for_file: implementation_imports, avoid_print
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as imglib;
import 'package:integration_test/integration_test.dart';
import 'package:passport_scanner/passport_scanner.dart';
import 'package:passport_scanner/src/mrz_line_image.dart';
import 'package:passport_scanner/src/mrz_reader.dart';
import 'package:passport_scanner/src/passport_edges.dart';
import 'package:path_provider/path_provider.dart';

const _asset = 'integration_test/assets/specimen_passport.jpg';
const _line1 = 'P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<';
const _line2 = 'L898902C36UTO7408122F1204159ZE184226B<<<<<10';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Tesseract reads the two lines cut out of the specimen', (
    tester,
  ) async {
    final data = await rootBundle.load(_asset);
    final image = imglib.decodeImage(data.buffer.asUint8List())!;

    // Where the specimen's lines were drawn (8 px per millimetre), boxed as
    // a text recognizer would report them.
    const left = 152.96, right = left + 44 * 20.32;
    const bottom = 740.0, height = 26.0, pitch = 50.8;
    List<Point<double>> box(double b) => [
      Point(left, b - height),
      Point(right, b - height),
      Point(right, b),
      Point(left, b),
    ];
    final mrz = locateMrz([box(bottom - pitch), box(bottom)])!;
    final lines = prepareLines(LinePreparation.fromImage(image, mrz)!)!;

    final reader = TesseractLineReader();
    addTearDown(reader.dispose);
    expect(await reader.ensureReady(), isTrue, reason: 'engine or model');

    final watch = Stopwatch()..start();
    final text = await reader.readLines(lines.lines);
    print('Tesseract read $text in ${watch.elapsedMilliseconds} ms');
    expect(text, hasLength(2));

    expect(_edits(text![0], _line1), lessThanOrEqualTo(_tolerance));
    expect(_edits(text[1], _line2), lessThanOrEqualTo(_tolerance));

    // The engine is kept: a second read does not load the model again.
    watch.reset();
    expect(await reader.readLines(lines.lines), text);
    print('second read: ${watch.elapsedMilliseconds} ms');
  });

  testWidgets('a still-image scan of the specimen goes through Tesseract', (
    tester,
  ) async {
    final data = await rootBundle.load(_asset);
    final directory = await getTemporaryDirectory();
    final file = File('${directory.path}/specimen_passport.jpg');
    await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    addTearDown(file.delete);

    final scan = await scanPassportImage(file.path, tryRotations: false);
    final d = scan.diagnostics;
    print(
      'engine ${d?.engine}; ML Kit ${d?.mlKitLines} '
      '(${d?.mlKitTime.inMilliseconds} ms); Tesseract ${d?.tesseractLines} '
      '(${d?.tesseractTime.inMilliseconds} ms, preparation '
      '${d?.preparationTime.inMilliseconds} ms)',
    );

    // ML Kit found the lines and Tesseract read them.
    expect(scan.failure, isNot(PassportScanFailure.unreadableImage));
    expect(scan.failure, isNot(PassportScanFailure.noMrzFound));
    expect(d!.tesseractLines, hasLength(2), reason: 'Tesseract did not run');
    expect(_edits(d.tesseractLines![0], _line1), lessThanOrEqualTo(_tolerance));
    expect(_edits(d.tesseractLines![1], _line2), lessThanOrEqualTo(_tolerance));

    // Whether its reading validates depends on the specimen's font (see the
    // top of this file). When it does, it is the one returned.
    if (d.tesseractResult != null) {
      expect(d.engine, MrzEngine.tesseract);
      expect(scan.result!.documentNumber, 'L898902C3');
      expect(scan.result!.surnames, 'ERIKSSON');
      expect(scan.result!.givenNames, 'ANNA MARIA');
    }
    if (scan.isSuccess) {
      expect(scan.imagePath, isNot(file.path), reason: 'page not cut out');
    }
  });
}

/// How many characters of a line may differ from what was drawn.
const _tolerance = 2;

/// Edit distance between a recognized line and the line as drawn.
int _edits(String read, String drawn) {
  final a = read.replaceAll(' ', '').toUpperCase();
  var row = List<int>.generate(drawn.length + 1, (j) => j);
  for (var i = 1; i <= a.length; i++) {
    final next = List<int>.filled(drawn.length + 1, i);
    for (var j = 1; j <= drawn.length; j++) {
      next[j] = [
        row[j] + 1,
        next[j - 1] + 1,
        row[j - 1] + (a[i - 1] == drawn[j - 1] ? 0 : 1),
      ].reduce(min);
    }
    row = next;
  }
  return row[drawn.length];
}
