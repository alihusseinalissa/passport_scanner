import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as imglib;
import 'package:passport_scanner/src/passport_edges.dart';

/// The MRZ glyph rows on the page, in millimetres from the top edge:
/// line 2 ends [mrzBottomMarginMm] above the bottom, line 1 sits one pitch
/// above it, and glyphs are 2.5 mm tall.
const _glyphHeightMm = 2.5;
const _line2Bottom = pageHeightMm - mrzBottomMarginMm;
const _line2Top = _line2Bottom - _glyphHeightMm;
const _line1Bottom = _line2Bottom - mrzLinePitchMm;
const _line1Top = _line1Bottom - _glyphHeightMm;

/// Page corners in millimetres, clockwise from top-left.
const _pageMm = [
  Point(0.0, 0.0),
  Point(pageWidthMm, 0.0),
  Point(pageWidthMm, pageHeightMm),
  Point(0.0, pageHeightMm),
];

/// A synthetic photo of a passport page lying on a plain background.
class Scene {
  Scene(this.page, {this.width = 480, this.height = 640})
    : toImage = homography(from: _pageMm, to: page.corners),
      toPage = homography(from: page.corners, to: _pageMm);

  /// Where the page sits in the image.
  final Quad page;
  final int width;
  final int height;
  final List<double> toImage;
  final List<double> toPage;

  /// The page as an image: light page, dark surround, dark MRZ glyph rows.
  imglib.Image render({int background = 60, int paper = 220, int ink = 30}) {
    final img = imglib.Image(width: width, height: height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final mm = applyHomography(toPage, Point(x + 0.5, y + 0.5));
        var l = background;
        if (mm.x >= 0 &&
            mm.x <= pageWidthMm &&
            mm.y >= 0 &&
            mm.y <= pageHeightMm) {
          l = paper;
          final inMrzColumns =
              mm.x >= mrzSideMarginMm && mm.x <= pageWidthMm - mrzSideMarginMm;
          final inLine1 = mm.y >= _line1Top && mm.y <= _line1Bottom;
          final inLine2 = mm.y >= _line2Top && mm.y <= _line2Bottom;
          if (inMrzColumns && (inLine1 || inLine2)) l = ink;
        }
        img.setPixelRgb(x, y, l, l, l);
      }
    }
    return img;
  }

  /// The two MRZ lines' corners as ML Kit would report them for this page,
  /// optionally with the right end of each line cut short by [cutMm] (as
  /// happens when ML Kit collapses a filler run).
  List<List<Point<double>>> mrzLines({
    double cutMm = 0,
    double cutLine2Mm = 0,
  }) {
    final right = pageWidthMm - mrzSideMarginMm;
    List<Point<double>> box(double top, double bottom, double r) => [
      applyHomography(toImage, Point(mrzSideMarginMm, top)),
      applyHomography(toImage, Point(r, top)),
      applyHomography(toImage, Point(r, bottom)),
      applyHomography(toImage, Point(mrzSideMarginMm, bottom)),
    ];
    return [
      box(_line1Top, _line1Bottom, right - cutMm),
      box(_line2Top, _line2Bottom, right - cutLine2Mm),
    ];
  }
}

/// A page of [widthPx] × 88/125 centred at ([cx], [cy]), rotated clockwise
/// by [degrees].
Quad rotatedPage(double cx, double cy, double widthPx, double degrees) {
  final w = widthPx / 2;
  final h = widthPx * pageHeightMm / pageWidthMm / 2;
  final r = degrees * pi / 180;
  Point<double> at(double x, double y) =>
      Point(cx + x * cos(r) - y * sin(r), cy + x * sin(r) + y * cos(r));
  return Quad(at(-w, -h), at(w, -h), at(w, h), at(-w, h));
}

void expectQuadNear(Quad actual, Quad expected, double tolerance) {
  for (var i = 0; i < 4; i++) {
    expect(
      actual.corners[i].distanceTo(expected.corners[i]),
      lessThan(tolerance),
      reason: 'corner $i: ${actual.corners[i]} vs ${expected.corners[i]}',
    );
  }
}

void main() {
  group('locateMrz', () {
    test('measures an axis-aligned block', () {
      final lines = [
        [
          const Point(100.0, 500.0),
          const Point(547.0, 500.0),
          const Point(547.0, 510.0),
          const Point(100.0, 510.0),
        ],
        [
          const Point(100.0, 526.0),
          const Point(547.0, 526.0),
          const Point(547.0, 536.0),
          const Point(100.0, 536.0),
        ],
      ];
      final m = locateMrz(lines)!;
      expect(m.origin.x, closeTo(100, 1e-6));
      expect(m.origin.y, closeTo(500, 1e-6));
      expect(m.direction.x, closeTo(1, 1e-6));
      expect(m.direction.y, closeTo(0, 1e-6));
      expect(m.width, closeTo(447, 1e-6));
      expect(m.height, closeTo(36, 1e-6));
      expect(m.linePitch, closeTo(26, 1e-6));
      // Pitch says 4.09 px/mm, width 4.00: within tolerance, so width wins.
      expect(m.pxPerMm, closeTo(447 / mrzWidthMm, 1e-9));
    });

    test('follows a rotated block and accepts corners in any order', () {
      final scene = Scene(rotatedPage(240, 320, 400, 12));
      final lines = scene.mrzLines();
      final shuffled = [lines[1].reversed.toList(), lines[0]];
      final m = locateMrz(shuffled)!;
      expect(atan2(m.direction.y, m.direction.x) * 180 / pi, closeTo(12, 0.2));
      // Origin is the top-left of line 1.
      expect(m.origin.distanceTo(lines[0][0]), lessThan(0.5));
      expect(m.width / m.pxPerMm, closeTo(mrzWidthMm, 0.5));
    });

    test('rejects a block standing on end', () {
      final lines = [
        [
          const Point(100.0, 100.0),
          const Point(110.0, 100.0),
          const Point(110.0, 547.0),
          const Point(100.0, 547.0),
        ],
        [
          const Point(126.0, 100.0),
          const Point(136.0, 100.0),
          const Point(136.0, 547.0),
          const Point(126.0, 547.0),
        ],
      ];
      expect(locateMrz(lines), isNull);
    });

    test('measures the width from the longer line', () {
      final scene = Scene(rotatedPage(240, 320, 400, 0));
      final full = locateMrz(scene.mrzLines())!;
      final cut = locateMrz(scene.mrzLines(cutMm: 30))!;
      expect(cut.width, closeTo(full.width, 0.5));
      expect(cut.pxPerMm, closeTo(full.pxPerMm, full.pxPerMm * 0.005));
    });

    test('takes the scale from the line pitch when both lines are cut', () {
      final scene = Scene(rotatedPage(240, 320, 400, 0));
      final full = locateMrz(scene.mrzLines())!;
      final cut = locateMrz(scene.mrzLines(cutMm: 20, cutLine2Mm: 20))!;
      expect(cut.width, lessThan(full.width * 0.85));
      expect(cut.pxPerMm, closeTo(full.pxPerMm, full.pxPerMm * 0.01));
    });
  });

  group('estimatePageFromMrz', () {
    test('lays the page out around the MRZ by the ICAO dimensions', () {
      const scale = 4.0;
      const m = MrzLocation(
        origin: Point(100, 500),
        direction: Point(1, 0),
        width: mrzWidthMm * scale,
        height: 36,
        linePitch: mrzLinePitchMm * scale,
      );
      final q = estimatePageFromMrz(m);
      final left = 100 - mrzSideMarginMm * scale;
      final bottom = 500 + 36 + mrzBottomMarginMm * scale;
      expect(q.topLeft.x, closeTo(left, 1e-6));
      expect(q.topRight.x, closeTo(left + pageWidthMm * scale, 1e-6));
      expect(q.bottomLeft.y, closeTo(bottom, 1e-6));
      expect(q.topLeft.y, closeTo(bottom - pageHeightMm * scale, 1e-6));
      expect(q.width / q.height, closeTo(pageWidthMm / pageHeightMm, 1e-6));
    });

    test('recovers a rotated page from its own MRZ to within a pixel', () {
      final scene = Scene(rotatedPage(240, 320, 400, -7));
      final prior = estimatePageFromMrz(locateMrz(scene.mrzLines())!);
      expectQuadNear(prior, scene.page, 1.0);
    });
  });

  group('refinePageEdges', () {
    test('snaps a misplaced estimate onto the page', () {
      final scene = Scene(rotatedPage(240, 320, 400, 5));
      final lum = Luminance(scene.render());
      // Prior 4 % too small and shifted 6 px right, 4 px down.
      final off = rotatedPage(246, 324, 384, 5);
      final refined = refinePageEdges(lum, off);
      expectQuadNear(refined, scene.page, 2.0);
    });

    test('finds the true page under perspective from a flat prior', () {
      // Keystone: top edge 8 % narrower than the bottom.
      final page = Quad(
        const Point(56, 180),
        const Point(424, 180),
        const Point(440, 462),
        const Point(40, 462),
      );
      final scene = Scene(page);
      final prior = estimatePageFromMrz(locateMrz(scene.mrzLines())!);
      // The flat prior misses the top corners by a good margin...
      expect(prior.topLeft.distanceTo(page.topLeft), greaterThan(8));
      // ...and refinement recovers them.
      final refined = refinePageEdges(Luminance(scene.render()), prior);
      expectQuadNear(refined, page, 2.5);
    });

    test('ignores a banner just inside the page and a table edge outside', () {
      final scene = Scene(rotatedPage(240, 330, 400, 6));
      final img = scene.render(background: 90, paper: 235);
      for (var y = 0; y < img.height; y++) {
        for (var x = 0; x < img.width; x++) {
          final mm = applyHomography(scene.toPage, Point(x + 0.5, y + 0.5));
          final inPage =
              mm.x >= 0 &&
              mm.x <= pageWidthMm &&
              mm.y >= 0 &&
              mm.y <= pageHeightMm;
          if (inPage && mm.y > 2 && mm.y < 9) {
            img.setPixelRgb(x, y, 120, 40, 40); // coloured header strip
          } else if (inPage &&
              mm.x > 8 &&
              mm.x < 40 &&
              mm.y > 15 &&
              mm.y < 55) {
            img.setPixelRgb(x, y, 80, 80, 90); // portrait
          } else if (!inPage && mm.y < -6 && mm.y > -30) {
            img.setPixelRgb(x, y, 30, 30, 30); // dark table edge above
          }
        }
      }
      final prior = estimatePageFromMrz(locateMrz(scene.mrzLines())!);
      final refined = refinePageEdges(Luminance(img), prior);
      expectQuadNear(refined, scene.page, 2.0);
    });

    test('does not mistake the MRZ for the bottom edge', () {
      final scene = Scene(rotatedPage(240, 320, 400, 0));
      // Page and background of the same brightness: only the ink has
      // contrast, and it must not attract the bottom edge inward.
      final lum = Luminance(scene.render(background: 220));
      final refined = refinePageEdges(lum, scene.page);
      expectQuadNear(refined, scene.page, 1e-6);
    });

    test('keeps the prior on a featureless image', () {
      final flat = imglib.Image(width: 480, height: 640)
        ..clear(imglib.ColorRgb8(128, 128, 128));
      final prior = rotatedPage(240, 320, 400, 3);
      final refined = refinePageEdges(Luminance(flat), prior);
      expectQuadNear(refined, prior, 1e-6);
    });

    test('recovers the page when a cut-short MRZ shrinks the prior', () {
      final scene = Scene(rotatedPage(240, 320, 400, 0));
      // Both lines 8 % short: within tolerance, so the prior is 8 % small.
      final prior = estimatePageFromMrz(
        locateMrz(scene.mrzLines(cutMm: 9, cutLine2Mm: 9))!,
      );
      expect(prior.width, lessThan(scene.page.width * 0.94));
      final refined = refinePageEdges(Luminance(scene.render()), prior);
      expectQuadNear(refined, scene.page, 2.0);
    });
  });

  group('warpQuad', () {
    test('an axis-aligned quad is a plain crop', () {
      final src = imglib.Image(width: 40, height: 30);
      for (var y = 0; y < 30; y++) {
        for (var x = 0; x < 40; x++) {
          src.setPixelRgb(x, y, x * 6, y * 8, 0);
        }
      }
      final out = warpQuad(
        src,
        const Quad(Point(10, 5), Point(30, 5), Point(30, 20), Point(10, 20)),
        width: 20,
        height: 15,
      );
      expect(out.width, 20);
      expect(out.height, 15);
      for (var y = 0; y < 15; y++) {
        for (var x = 0; x < 20; x++) {
          final p = out.getPixel(x, y);
          expect(p.r, (10 + x) * 6, reason: '($x,$y) r');
          expect(p.g, (5 + y) * 8, reason: '($x,$y) g');
        }
      }
    });

    test('rectifies a rotated page to an upright, borderless image', () {
      final scene = Scene(rotatedPage(240, 320, 400, 9));
      final size = rectifiedSize(scene.page);
      final out = warpQuad(
        scene.render(),
        scene.page,
        width: size.width,
        height: size.height,
      );
      expect(
        size.width / size.height,
        closeTo(pageWidthMm / pageHeightMm, 0.01),
      );
      // Every border pixel one step in from the edge is paper, not table.
      for (var x = 1; x < out.width - 1; x++) {
        expect(out.getPixel(x, 1).r, greaterThan(150), reason: 'top $x');
        expect(
          out.getPixel(x, out.height - 2).r,
          greaterThan(150),
          reason: 'bottom $x',
        );
      }
      for (var y = 1; y < out.height - 1; y++) {
        expect(out.getPixel(1, y).r, greaterThan(150), reason: 'left $y');
        expect(
          out.getPixel(out.width - 2, y).r,
          greaterThan(150),
          reason: 'right $y',
        );
      }
      // And the MRZ ink lands where the layout says.
      final mrzY = ((_line2Top + _line2Bottom) / 2 / pageHeightMm * out.height)
          .round();
      expect(out.getPixel(out.width ~/ 2, mrzY).r, lessThan(80));
    });

    test('fills pixels outside the source with black', () {
      final src = imglib.Image(width: 20, height: 20)
        ..clear(imglib.ColorRgb8(200, 200, 200));
      final out = warpQuad(
        src,
        const Quad(Point(-10, 0), Point(10, 0), Point(10, 10), Point(-10, 10)),
        width: 20,
        height: 10,
      );
      expect(out.getPixel(2, 5).r, 0);
      expect(out.getPixel(17, 5).r, 200);
    });
  });

  group('insetQuad', () {
    test('moves every edge inward by the given distance', () {
      const q = Quad(
        Point(10, 10),
        Point(110, 10),
        Point(110, 60),
        Point(10, 60),
      );
      final i = insetQuad(q, 2);
      expect(i.topLeft.x, closeTo(12, 1e-9));
      expect(i.topLeft.y, closeTo(12, 1e-9));
      expect(i.bottomRight.x, closeTo(108, 1e-9));
      expect(i.bottomRight.y, closeTo(58, 1e-9));
    });

    test('keeps a rotated quad\'s shape', () {
      final q = rotatedPage(240, 320, 400, 20);
      final i = insetQuad(q, 3);
      expect(i.width, closeTo(q.width - 6, 1e-6));
      expect(i.height, closeTo(q.height - 6, 1e-6));
      expect(i.isConvex, isTrue);
    });
  });

  group('homography', () {
    test('maps the four defining points exactly', () {
      final from = [
        const Point(0.0, 0.0),
        const Point(10.0, 0.0),
        const Point(10.0, 10.0),
        const Point(0.0, 10.0),
      ];
      final to = [
        const Point(3.0, 4.0),
        const Point(21.0, 6.0),
        const Point(19.0, 25.0),
        const Point(1.0, 22.0),
      ];
      final h = homography(from: from, to: to);
      for (var i = 0; i < 4; i++) {
        expect(applyHomography(h, from[i]).distanceTo(to[i]), lessThan(1e-9));
      }
    });
  });

  group('isPlausiblePage', () {
    test('accepts a page inside the frame and one slightly overhanging', () {
      expect(isPlausiblePage(rotatedPage(240, 320, 400, 0), 480, 640), isTrue);
      expect(isPlausiblePage(rotatedPage(240, 320, 500, 0), 480, 640), isTrue);
    });

    test('rejects a page mostly outside the frame and a twisted quad', () {
      expect(
        isPlausiblePage(rotatedPage(-100, 320, 400, 0), 480, 640),
        isFalse,
      );
      const twisted = Quad(
        Point(0, 0),
        Point(100, 100),
        Point(100, 0),
        Point(0, 100),
      );
      expect(isPlausiblePage(twisted, 480, 640), isFalse);
    });
  });

  test('Luminance reads back grey levels', () {
    final img = imglib.Image(width: 2, height: 1)
      ..setPixelRgb(0, 0, 255, 255, 255)
      ..setPixelRgb(1, 0, 0, 0, 0);
    final lum = Luminance(img);
    expect(lum.at(0, 0), 255);
    expect(lum.at(1, 0), 0);
    expect(lum.at(2, 0), isNull);
    expect(Uint8List(0), isEmpty); // keeps the typed_data import honest
  });
}
