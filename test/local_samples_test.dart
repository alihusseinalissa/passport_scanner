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
import 'package:passport_scanner/src/mrz_reader.dart';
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
Map<String, String>? _pipeline(List<String> raw) =>
    _fields(parseRecognizedLines(raw)?.result);

void main() {
  final folder = Platform.environment['PASSPORT_SAMPLES'];
  final model = Platform.environment['PASSPORT_MODEL'] ?? 'mrz_fast';
  final whitelist = Platform.environment['PASSPORT_WHITELIST'] == '1';

  // PASSPORT_PITCH shrinks each photo until an MRZ character is that many
  // pixels wide, as in a camera frame (about 20 on a phone), and
  // PASSPORT_BLUR then blurs it by that radius. The targets below are for
  // the photos as they are, so they are not checked in this mode.
  final pitch = double.tryParse(Platform.environment['PASSPORT_PITCH'] ?? '');
  final blur = int.tryParse(Platform.environment['PASSPORT_BLUR'] ?? '') ?? 0;
  final only = Platform.environment['PASSPORT_MODES']?.split(',');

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
        final truth = _pipeline((s['truth'] as List).cast<String>())!;

        // How much the photo is shrunk to imitate a camera frame.
        var f = 1.0;
        var frame = upright;
        if (pitch != null) {
          final full = locateMrz([
            for (final line in s['lines'] as List)
              [
                for (final c in line as List)
                  Point((c[0] as num).toDouble(), (c[1] as num).toDouble()),
              ],
          ])!;
          f = min(1.0, pitch / (full.pxPerMm * mrzWidthMm / 44));
          frame = imglib.copyResize(
            upright,
            width: (upright.width * f).round(),
            interpolation: imglib.Interpolation.average,
          );
          if (blur > 0) frame = imglib.gaussianBlur(frame, radius: blur);
        }
        final gray = GrayImage.fromImage(frame);

        final box = [
          for (final v in (s['box'] as List).cast<int>()) (v * f).round(),
        ];
        // Corner points of the two lines, as a recognizer would report
        // them; [cut] drops that share of each line's right end (lost
        // fillers) and [grow] inflates each box's height.
        MrzLocation? locate({double cut = 0, double grow = 0}) => locateMrz([
          for (final line in s['lines'] as List)
            () {
              final p = [
                for (final c in line as List)
                  Point((c[0] as num) * f, (c[1] as num) * f),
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
          if (only != null && !only.contains(mode)) continue;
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
          report.write(' ${lines.map((l) => l.length).join('/')}');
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
      if (pitch != null) return;
      expect(totals['located']!['correct'], greaterThanOrEqualTo(11));
      expect(totals['located']!['wrong'], lessThanOrEqualTo(1));
    },
  );

  // Frames recorded on a phone by the example app's FrameRecorder, pulled
  // into PASSPORT_LIVE (one folder per scan). Each is prepared again with
  // the code as it is now and read with the desktop Tesseract, so a change
  // to the preparation can be judged on real camera frames.
  final live = Platform.environment['PASSPORT_LIVE'];
  test(
    'line preparation on recorded camera frames',
    skip: live == null ? 'PASSPORT_LIVE is not set' : null,
    timeout: const Timeout(Duration(minutes: 10)),
    () async {
      final tessdata =
          Platform.environment['PASSPORT_TESSDATA'] ??
          '${Platform.environment['PASSPORT_SAMPLES']}/tessdata';
      final work = Directory.systemTemp.createTempSync('mrz_live_');
      addTearDown(() => work.deleteSync(recursive: true));
      final keep = Platform.environment['PASSPORT_KEEP'];

      String key(MRZResult r) => _fields(r)!.values.join('|');
      var frames = 0, valid = 0, agreeing = 0, differing = 0;
      var deviceValid = 0, mlKitValid = 0;
      final scans = Directory(live!).listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final scan in scans) {
        final saved = [
          for (final f in scan.listSync().whereType<File>())
            if (f.path.endsWith('.json')) f,
        ]..sort((a, b) => a.path.compareTo(b.path));
        final name = scan.uri.pathSegments.lastWhere((s) => s.isNotEmpty);

        // What the scan most often validated to, by either recognizer, is
        // taken as its truth.
        final votes = <String, int>{};
        final headers = <Map<String, dynamic>>[];
        for (final f in saved) {
          final h = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
          headers.add(h);
          for (final lines in [h['mlKitLines'], h['tesseractLines']]) {
            if (lines == null) continue;
            final r = parseRecognizedLines((lines as List).cast<String>());
            if (r != null) {
              votes[key(r.result)] = (votes[key(r.result)] ?? 0) + 1;
            }
          }
        }
        final truth = votes.isEmpty
            ? null
            : (votes.entries.toList()
                    ..sort((a, b) => b.value.compareTo(a.value)))
                  .first
                  .key;

        final report = StringBuffer('$name:');
        for (final (i, f) in saved.indexed) {
          final h = headers[i];
          final pixels = File(
            f.path.replaceAll('.json', '.gray'),
          ).readAsBytesSync();
          final images = prepareLines(LinePreparation.restore(h, pixels));
          final lines = <String>[];
          for (final (n, line) in (images?.lines ?? <GrayImage>[]).indexed) {
            final png = File('${keep ?? work.path}/${name}_${i}_$n.png')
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
            ]);
            lines.add((out.stdout as String).trim().split('\n').first.trim());
          }
          final result = parseRecognizedLines(lines)?.result;
          frames++;
          if (h['tesseractValid'] == true) deviceValid++;
          if (h['mlKitValid'] == true) mlKitValid++;
          final verdict = result == null
              ? '-'
              : key(result) == truth
              ? 'ok'
              : 'DIFF';
          if (result != null) valid++;
          if (verdict == 'ok') agreeing++;
          if (verdict == 'DIFF') differing++;
          report.write(
            ' $verdict(${lines.map((l) => l.replaceAll(' ', '').length).join('/')})',
          );
        }
        // ignore: avoid_print
        print(report);
      }
      // ignore: avoid_print
      print(
        'live: $frames frames; Tesseract now valid on $valid '
        '($agreeing agree with the scan, $differing differ); on the device '
        'it was valid on $deviceValid, ML Kit on $mlKitValid',
      );
    },
  );
}
