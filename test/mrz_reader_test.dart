import 'package:flutter_test/flutter_test.dart';
import 'package:mrz_parser/mrz_parser.dart';
import 'package:passport_scanner/src/mrz_postprocess.dart';
import 'package:passport_scanner/src/mrz_reader.dart';

const _line1 = 'P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<';
const _line2 = 'L898902C36UTO7408122F1204159ZE184226B<<<<<10';

void main() {
  group('parseRecognizedLines', () {
    test('parses a clean read and returns the lines it parsed', () {
      final parsed = parseRecognizedLines([_line1, _line2])!;
      expect(parsed.result.documentNumber, 'L898902C3');
      expect(parsed.result.givenNames, 'ANNA MARIA');
      expect(parsed.lines, [_line1, _line2]);
    });

    test('accepts the spaces and lower case a recognizer may emit', () {
      final parsed = parseRecognizedLines([
        'P<UTOERIKSSON<<ANNA<MARIA <<<<<<<<<<<<<<<<<<<',
        _line2.toLowerCase(),
      ]);
      expect(parsed?.result.surnames, 'ERIKSSON');
    });

    test('applies the same repairs as for ML Kit text', () {
      // Collapsed fillers in line 1 and a look-alike in the nationality.
      final parsed = parseRecognizedLines([
        'P<UTOERIKSSON<<ANNA<MARIA<<<<<<<',
        _line2.replaceFirst('UTO', 'UT0'),
      ])!;
      expect(parsed.lines, [_line1, _line2]);
    });

    test('drops a page edge read as an extra character of line 2', () {
      for (final lower in ['I$_line2', '${_line2}1']) {
        final parsed = parseRecognizedLines([_line1, lower]);
        expect(parsed?.lines, [_line1, _line2], reason: lower);
      }
    });

    test('does not drop a character of line 2 that the check digits need', () {
      // An extra character inside the line: neither end can be dropped.
      final lower = '${_line2.substring(0, 20)}7${_line2.substring(20)}';
      expect(parseRecognizedLines([_line1, lower]), isNull);
    });

    test('drops junk before the P of line 1', () {
      final parsed = parseRecognizedLines(['1$_line1', _line2]);
      expect(parsed?.lines, [_line1, _line2]);
    });

    test('never shortens line 1 at its end or inside', () {
      // An extra letter inside the surname makes the line 45 long. Dropping
      // the last filler would turn it into a valid MRZ with a wrong name —
      // line 1 has no check digit — so the read must be rejected instead.
      final upper = _line1.replaceFirst('ERIKSSON', 'ERIKSSKON');
      expect(upper.length, td3LineLength + 1);
      expect(parseRecognizedLines([upper, _line2]), isNull);
    });

    test('rejects text that is not two MRZ-shaped lines', () {
      expect(parseRecognizedLines([_line1]), isNull);
      expect(parseRecognizedLines([_line1, 'hello, world']), isNull);
      expect(parseRecognizedLines([_line1, _line2, _line2]), isNull);
      expect(parseRecognizedLines(const []), isNull);
    });

    test('rejects a read that fails its check digits', () {
      final lower = _line2.replaceFirst('7408122', '7408123');
      expect(parseRecognizedLines([_line1, lower]), isNull);
    });
  });

  group('EngineArbiter', () {
    final good = parseRecognizedLines([_line1, _line2])!.result;
    // What ML Kit makes of the same passport when it reads the filler after
    // the given names as K: valid by every check digit, and wrong.
    final MRZResult misread = parseRecognizedLines([
      _line1.replaceFirst('MARIA<', 'MARIAK'),
      _line2,
    ])!.result;

    test('the misread used here really does validate', () {
      expect(misread.givenNames, 'ANNA MARIAK');
    });

    test("uses Tesseract's result whenever it validates", () {
      final arbiter = EngineArbiter();
      final choice = arbiter.choose(
        tesseract: good,
        mlKit: misread,
        tesseractAvailable: true,
      );
      expect(choice.result, same(good));
      expect(choice.engine, MrzEngine.tesseract);
    });

    test('holds ML Kit back until Tesseract has failed four times', () {
      final arbiter = EngineArbiter();
      for (var i = 0; i < 3; i++) {
        final held = arbiter.choose(
          tesseract: null,
          mlKit: misread,
          tesseractAvailable: true,
        );
        expect(held.result, isNull, reason: 'frame ${i + 1}');
        expect(held.engine, isNull);
      }
      final fallback = arbiter.choose(
        tesseract: null,
        mlKit: misread,
        tesseractAvailable: true,
      );
      expect(fallback.result, same(misread));
      expect(fallback.engine, MrzEngine.mlKit);
    });

    test('a Tesseract success starts the count again', () {
      final arbiter = EngineArbiter(patience: 2);
      ({MRZResult? result, MrzEngine? engine}) miss() => arbiter.choose(
        tesseract: null,
        mlKit: misread,
        tesseractAvailable: true,
      );
      expect(miss().result, isNull);
      arbiter.choose(tesseract: good, mlKit: misread, tesseractAvailable: true);
      expect(miss().result, isNull);
      expect(miss().result, same(misread));
    });

    test('reset starts the count again', () {
      final arbiter = EngineArbiter(patience: 2);
      ({MRZResult? result, MrzEngine? engine}) miss() => arbiter.choose(
        tesseract: null,
        mlKit: misread,
        tesseractAvailable: true,
      );
      expect(miss().result, isNull);
      arbiter.reset();
      expect(miss().result, isNull);
      expect(miss().result, same(misread));
    });

    test('with patience 1 the fallback is immediate', () {
      final choice = EngineArbiter(
        patience: 1,
      ).choose(tesseract: null, mlKit: misread, tesseractAvailable: true);
      expect(choice.engine, MrzEngine.mlKit);
    });

    test('ML Kit decides alone when Tesseract is unavailable', () {
      final arbiter = EngineArbiter();
      final choice = arbiter.choose(
        tesseract: null,
        mlKit: misread,
        tesseractAvailable: false,
      );
      expect(choice.result, same(misread));
      expect(choice.engine, MrzEngine.mlKit);
    });

    test('yields nothing when neither reading validates', () {
      final arbiter = EngineArbiter(patience: 1);
      for (final available in [true, false]) {
        final choice = arbiter.choose(
          tesseract: null,
          mlKit: null,
          tesseractAvailable: available,
        );
        expect(choice.result, isNull);
        expect(choice.engine, isNull);
      }
    });
  });
}
