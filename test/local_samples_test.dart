// Runs the Dart line preparation over real passport photos kept outside the
// repository, reads the lines with the desktop `tesseract` program and scores
// them through the package's own pipeline.
//
// Skipped unless PASSPORT_SAMPLES names a folder holding `samples.json`:
//
//   PASSPORT_SAMPLES=/path/to/folder flutter test test/local_samples_test.dart
//
// `samples.json` lists, per photo: `path`, `rot` (clockwise degrees to make
// it upright), `box` (a loose rectangle around the MRZ), `lines` (corner
// points of each MRZ line, as a text recognizer would report them), `truth`
// (the two MRZ lines) and `duplicate`; plus `tessdata`, the folder holding
// the model. Nothing from that folder belongs in version control.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as imglib;
import 'package:mrz_parser/mrz_parser.dart';
import 'package:passport_scanner/src/mrz_line_image.dart';
import 'package:passport_scanner/src/mrz_postprocess.dart';
import 'package:passport_scanner/src/passport_edges.dart';

Map<String, String>? _fields(MRZResult? r) => r == null
    ? null
    : {
        'documentType': r.documentType,
        'countryCode': r.countryCode,
        'surnames': r.surnames,
        'givenNames': r.givenNames,
        'documentNumber': r.documentNumber,
        'nationality': r.nationalityCountryCode,
        'birthDate': r.birthDate.toIso8601String().substring(0, 10),
        'sex': r.sex.name,
        'expiryDate': r.expiryDate.toIso8601String().substring(0, 10),
        'personalNumber': r.personalNumber,
      };

/// The package's steps after recognition; `null` when the read is rejected.
Map<String, String>? _pipeline(List<String> raw) {
  final shaped = raw.map((l) => l.toUpperCase().replaceAll(' ', '')).toList();
  if (shaped.length != 2 || !shaped.every(isMrzShaped)) return null;
  return _fields(
    parseWithArbitration(
      normalizeTd3(restoreFillers(shaped.map(cleanup).toList())),
    ),
  );
}

void main() {
  final folder = Platform.environment['PASSPORT_SAMPLES'];
  final model = Platform.environment['PASSPORT_MODEL'] ?? 'mrz_fast';
  final whitelist = Platform.environment['PASSPORT_WHITELIST'] == '1';

  test(
    'line preparation on local sample passports',
    skip: folder == null ? 'PASSPORT_SAMPLES is not set' : null,
    timeout: const Timeout(Duration(minutes: 10)),
    () async {
      final manifest =
          jsonDecode(File('$folder/samples.json').readAsStringSync())
              as Map<String, dynamic>;
      final tessdata = manifest['tessdata'] as String;
      final work = Directory.systemTemp.createTempSync('mrz_lines_');
      addTearDown(() => work.deleteSync(recursive: true));

      Future<String> read(GrayImage line, String name) async {
        final png = File('${work.path}/$name.png')
          ..writeAsBytesSync(imglib.encodePng(line.toImage()));
        final out = await Process.run('tesseract', [
          png.path,
          'stdout',
          '--tessdata-dir',
          tessdata,
          '-l',
          model,
          '--psm',
          '7',
          if (whitelist) ...[
            '-c',
            'tessedit_char_whitelist=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789<',
          ],
        ]);
        return (out.stdout as String).trim().split('\n').first.trim();
      }

      final totals = {
        for (final mode in ['box', 'located', 'cut', 'loose'])
          mode: {'correct': 0, 'rejected': 0, 'wrong': 0},
      };
      var milliseconds = 0;
      var prepared = 0;
      for (final s
          in (manifest['samples'] as List).cast<Map<String, dynamic>>()) {
        if (s['duplicate'] == true) continue;
        final decoded = imglib.bakeOrientation(
          imglib.decodeImage(File(s['path'] as String).readAsBytesSync())!,
        );
        final rot = s['rot'] as int;
        final upright = rot == 0
            ? decoded
            : imglib.copyRotate(decoded, angle: rot);
        final size = (s['upright_size'] as List).cast<int>();
        expect([upright.width, upright.height], size, reason: 'orientation');
        final gray = GrayImage.fromImage(upright);
        final truth = _pipeline((s['truth'] as List).cast<String>())!;

        final box = (s['box'] as List).cast<int>();
        // Corner points of the two lines, as a recognizer would report
        // them; [cut] drops that share of each line's right end (lost
        // fillers) and [grow] inflates each box's height.
        MrzLocation? locate({double cut = 0, double grow = 0}) => locateMrz([
          for (final line in s['lines'] as List)
            () {
              final p = [
                for (final c in line as List)
                  Point((c[0] as num).toDouble(), (c[1] as num).toDouble()),
              ];
              Point<double> mix(Point<double> a, Point<double> b, double t) =>
                  Point(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
              final tl = mix(p[0], p[3], -grow), bl = mix(p[0], p[3], 1 + grow);
              final tr = mix(p[1], p[2], -grow), br = mix(p[1], p[2], 1 + grow);
              return [tl, mix(tl, tr, 1 - cut), mix(bl, br, 1 - cut), bl];
            }(),
        ]);
        (BandRegion, double)? around(MrzLocation? mrz) {
          if (mrz == null) return null;
          final band = bandAround(mrz);
          return (band.region, band.scale);
        }

        final inputs = <String, (BandRegion, double)?>{
          'box': (
            BandRegion(
              origin: Point(box[0].toDouble(), box[1].toDouble()),
              direction: const Point(1.0, 0.0),
              width: (box[2] - box[0]).toDouble(),
              height: (box[3] - box[1]).toDouble(),
            ),
            2000 / (box[2] - box[0]),
          ),
          'located': around(locate()),
          'cut': around(locate(cut: 0.3)),
          'loose': around(locate(grow: 0.35)),
        };

        final report = StringBuffer('#${s['index']}');
        for (final MapEntry(key: mode, value: input) in inputs.entries) {
          List<String> lines = const [];
          if (input != null) {
            final watch = Stopwatch()..start();
            final images = prepareMrzLines(gray, input.$1, input.$2);
            milliseconds += watch.elapsedMilliseconds;
            prepared++;
            if (images != null) {
              lines = [
                for (var n = 0; n < images.lines.length; n++)
                  await read(images.lines[n], '${s['index']}_${mode}_$n'),
              ];
            }
          }
          final result = _pipeline(lines);
          final outcome = result == null
              ? 'rejected'
              : truth.keys.every((k) => truth[k] == result[k])
              ? 'correct'
              : 'wrong';
          totals[mode]![outcome] = totals[mode]![outcome]! + 1;
          report.write('  $mode: $outcome');
          if (outcome == 'wrong') {
            report.write(
              ' ${truth.keys.where((k) => truth[k] != result![k]).toList()}',
            );
          }
          if (outcome == 'rejected') {
            report.write(' ${lines.map((l) => l.length).toList()}');
          }
        }
        // ignore: avoid_print
        print(report);
      }
      // ignore: avoid_print
      print(
        '$model${whitelist ? ' +whitelist' : ''}: $totals; preparation '
        '${(milliseconds / prepared).round()} ms per band',
      );

      // The Python preparation this was ported from gave 11 correct and
      // 1 wrong of 17 with the same model. 'located' is what the package
      // does: the band is placed from the recognizer's line boxes. The other
      // modes show how far the boxes can be off before reads suffer.
      expect(totals['located']!['correct'], greaterThanOrEqualTo(11));
      expect(totals['located']!['wrong'], lessThanOrEqualTo(1));
    },
  );
}
