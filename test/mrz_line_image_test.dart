import 'dart:math';
import 'dart:typed_data';

import 'package:camerawesome/camerawesome_plugin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as imglib;
import 'package:passport_scanner/src/frame_crop.dart';
import 'package:passport_scanner/src/mrz_line_image.dart';
import 'package:passport_scanner/src/passport_edges.dart';

// The bitmap font has no `<` glyph, and what the glyphs are does not matter
// here, so the fillers are drawn as `K`.
const _line1 = 'PKUTOERIKSSONKKANNAKMARIAKKKKKKKKKKKKKKKKKKK';
const _line2 = 'L898902C36UTO7408122F1204159ZE184226BKKKKK10';

/// Where the synthetic scene puts its two lines of text.
const _textLeft = 80;
const _line1Top = 100;
const _line2Top = 150;

/// A page with two lines of text (or one), lit unevenly: the paper runs from
/// dark on the left to bright on the right, as under a shadow.
imglib.Image _scene({bool twoLines = true}) {
  final img = imglib.Image(width: 900, height: 320);
  for (var y = 0; y < img.height; y++) {
    for (var x = 0; x < img.width; x++) {
      final v = 110 + (120 * x / img.width).round();
      img.setPixelRgb(x, y, v, v, v);
    }
  }
  final ink = imglib.ColorRgb8(20, 20, 20);
  imglib.drawString(
    img,
    _line1,
    font: imglib.arial24,
    x: _textLeft,
    y: _line1Top,
    color: ink,
  );
  if (twoLines) {
    imglib.drawString(
      img,
      _line2,
      font: imglib.arial24,
      x: _textLeft,
      y: _line2Top,
      color: ink,
    );
  }
  return img;
}

/// Columns of [img] holding ink, by its darkest pixel.
(int, int) _inkedColumns(GrayImage img) {
  var first = img.width, last = -1;
  for (var x = 0; x < img.width; x++) {
    for (var y = 0; y < img.height; y++) {
      if (img.bytes[y * img.width + x] < 128) {
        first = min(first, x);
        last = max(last, x);
        break;
      }
    }
  }
  return (first, last);
}

void main() {
  group('prepareMrzLines', () {
    final gray = GrayImage.fromImage(_scene());
    const region = BandRegion(
      origin: Point(20.0, 70.0),
      direction: Point(1.0, 0.0),
      width: 860,
      height: 140,
    );

    test('cuts two lines, dark on white, whatever the lighting', () {
      final out = prepareMrzLines(gray, region, 2.0)!;
      expect(out.lines, hasLength(2));
      expect(out.angle.abs(), lessThanOrEqualTo(0.2));
      for (final line in out.lines) {
        // The border is white, and so is most of the image: the uneven
        // paper is gone.
        expect(line.bytes.first, 255);
        final white = line.bytes.where((v) => v > 230).length;
        expect(white / line.bytes.length, greaterThan(0.6));
        expect(line.bytes.any((v) => v < 60), isTrue);
        // Trimmed to the text: far narrower than the 1720-pixel band, with
        // ink starting right after the border and margin.
        expect(line.width, lessThan(1620));
        final (first, last) = _inkedColumns(line);
        expect(first, lessThan(80));
        expect(line.width - last, lessThan(80));
      }
      // The whole of each line is kept, long run of repeated glyphs
      // included: the text is over 500 source pixels wide, cut at 2×.
      expect(out.lines.every((l) => l.width > 1000), isTrue);
    });

    test('measures and removes a tilt of the band', () {
      // The band is placed 2° off the text, so the text runs at +2° inside
      // it — in whichever sense the region was turned.
      for (final off in [-2.0, 1.5]) {
        final a = off * pi / 180;
        final tilted = BandRegion(
          origin: Point(
            450 - 430 * cos(a) + 70 * sin(a),
            140 - 430 * sin(a) - 70 * cos(a),
          ),
          direction: Point(cos(a), sin(a)),
          width: 860,
          height: 140,
        );
        final out = prepareMrzLines(gray, tilted, 2.0)!;
        expect(out.angle, closeTo(-off, 0.35));
        expect(out.lines, hasLength(2));
      }
    });

    test('gives up when there is only one line', () {
      final single = GrayImage.fromImage(_scene(twoLines: false));
      expect(prepareMrzLines(single, region, 2.0), isNull);
    });

    test('gives up on a blank or tiny band', () {
      final blank = GrayImage(900, 320)..bytes.fillRange(0, 900 * 320, 180);
      expect(prepareMrzLines(blank, region, 2.0), isNull);
      expect(prepareMrzLines(gray, region, 0.1), isNull);
    });

    test('scales an oversized request down instead of failing', () {
      final out = prepareMrzLines(gray, region, 8.0);
      expect(out, isNotNull);
      expect(out!.lines.every((l) => l.width <= 2600 + 48), isTrue);
    });
  });

  group('bandAround', () {
    MrzLocation location(double width) => MrzLocation(
      origin: const Point(100, 400),
      direction: const Point(1, 0),
      width: width,
      height: 60,
      linePitch: 40,
    );

    test('adds a margin of three characters to a full-width MRZ', () {
      // 40 px between lines = 6.35 mm, so the 44 characters span 704 px.
      final band = bandAround(location(704));
      expect(band.scale, closeTo(40 / 16, 1e-6));
      expect(band.region.width, closeTo(704 + 6 * 16, 1e-6));
      expect(band.region.origin.x, closeTo(100 - 48, 1e-6));
      expect(band.region.origin.y, lessThan(400));
      expect(band.region.height, greaterThan(60));
    });

    test('extends a truncated MRZ on both sides', () {
      final band = bandAround(location(500));
      // Scale comes from the line pitch, not the short width.
      expect(band.scale, closeTo(40 / 16, 1e-6));
      expect(band.region.origin.x, lessThan(100 - 204));
      expect(
        band.region.origin.x + band.region.width,
        greaterThan(100 + 704 + 48),
      );
    });
  });

  group('grayRegionOfFrame', () {
    final rgb = _scene();
    final small = imglib.copyCrop(rgb, x: 60, y: 80, width: 64, height: 48);

    Uint8List nv21(imglib.Image img) {
      final w = img.width, h = img.height;
      final out = Uint8List(w * h * 3 ~/ 2)
        ..fillRange(w * h, w * h * 3 ~/ 2, 128);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          out[y * w + x] = img.getPixel(x, y).r.toInt();
        }
      }
      return out;
    }

    Uint8List bgra(imglib.Image img, int pad) {
      final stride = img.width * 4 + pad;
      final out = Uint8List(stride * img.height);
      for (var y = 0; y < img.height; y++) {
        for (var x = 0; x < img.width; x++) {
          final p = img.getPixel(x, y);
          final i = y * stride + x * 4;
          out[i] = p.b.toInt();
          out[i + 1] = p.g.toInt();
          out[i + 2] = p.r.toInt();
          out[i + 3] = 255;
        }
      }
      return out;
    }

    for (final degrees in [0, 90, 180, 270]) {
      for (final format in [
        InputAnalysisImageFormat.nv21,
        InputAnalysisImageFormat.bgra8888,
      ]) {
        test('${format.name} frame needing $degrees° matches the upright '
            'image', () {
          final isBgra = format == InputAnalysisImageFormat.bgra8888;
          final frame = RawFrame(
            bytes: isBgra ? bgra(small, 32) : nv21(small),
            width: small.width,
            height: small.height,
            format: format,
            bytesPerRow: isBgra ? small.width * 4 + 32 : small.width,
            uprightDegrees: degrees,
          );
          // The scene is grey, so the Y plane written above is the
          // luminance the BGRA path computes, and the upright image is the
          // scene turned by [degrees].
          final upright = GrayImage.fromImage(
            degrees == 0 ? small : imglib.copyRotate(small, angle: degrees),
          );
          const rect = Rectangle(5, 7, 30, 20);
          final region = grayRegionOfFrame(frame, rect);
          expect(region.width, 30);
          expect(region.height, 20);
          for (var y = 0; y < rect.height; y++) {
            for (var x = 0; x < rect.width; x++) {
              expect(
                region.bytes[y * rect.width + x],
                upright.bytes[(y + rect.top) * upright.width + x + rect.left],
                reason: '($x, $y)',
              );
            }
          }
        });
      }
    }
  });

  test('BandRegion.boundsIn clips to the image and pads', () {
    const region = BandRegion(
      origin: Point(-10.0, 20.0),
      direction: Point(1.0, 0.0),
      width: 100,
      height: 30,
    );
    expect(region.boundsIn(80, 60), const Rectangle(0, 18, 80, 34));
    expect(region.boundsIn(80, 10), isNull);
    final shifted = region.shifted(const Point(0, 18));
    expect(shifted.origin, const Point(-10.0, 2.0));
  });

  test('a LinePreparation survives being saved and restored', () {
    final saved = LinePreparation(
      GrayImage(3, 2, Uint8List.fromList([1, 2, 3, 4, 5, 6])),
      const BandRegion(
        origin: Point(1.5, -2),
        direction: Point(0.6, 0.8),
        width: 120,
        height: 30.5,
      ),
      2.25,
    );
    final restored = LinePreparation.restore(
      saved.describe(),
      saved.source.bytes,
    );
    expect(restored.source.width, 3);
    expect(restored.source.height, 2);
    expect(restored.source.bytes, [1, 2, 3, 4, 5, 6]);
    expect(restored.region.origin, const Point(1.5, -2.0));
    expect(restored.region.direction, const Point(0.6, 0.8));
    expect(restored.region.width, 120);
    expect(restored.region.height, 30.5);
    expect(restored.scale, 2.25);
  });
}
