import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as imglib;

import 'scan_geometry.dart' show passportAspectRatio;

// ICAO 9303 Part 4 layout of a TD3 (passport) data page, in millimetres.
// The MRZ is 44 OCR-B characters at 2.54 mm pitch on two lines 6.35 mm
// apart, centred horizontally near the bottom edge of the page.

/// Width of the data page.
const pageWidthMm = 125.0;

/// Height of the data page.
const pageHeightMm = 88.0;

/// Nominal width of the 44 printed MRZ characters.
const mrzWidthMm = 44 * 2.54;

/// Vertical pitch between the two MRZ lines.
const mrzLinePitchMm = 6.35;

/// Margin from the page's side edges to the first/last MRZ character.
const mrzSideMarginMm = (pageWidthMm - mrzWidthMm) / 2;

/// Distance from the bottom of the lower MRZ line's glyphs to the bottom
/// edge of the page. Real passports vary by about a millimetre around this;
/// [refinePageEdges] finds the true edge.
const mrzBottomMarginMm = 5.5;

/// A quadrilateral with corners named for an upright document.
class Quad {
  const Quad(this.topLeft, this.topRight, this.bottomRight, this.bottomLeft);

  final Point<double> topLeft;
  final Point<double> topRight;
  final Point<double> bottomRight;
  final Point<double> bottomLeft;

  /// Corners in clockwise order, starting top-left.
  List<Point<double>> get corners => [
    topLeft,
    topRight,
    bottomRight,
    bottomLeft,
  ];

  /// Mean length of the top and bottom edges.
  double get width =>
      (topLeft.distanceTo(topRight) + bottomLeft.distanceTo(bottomRight)) / 2;

  /// Mean length of the left and right edges.
  double get height =>
      (topLeft.distanceTo(bottomLeft) + topRight.distanceTo(bottomRight)) / 2;

  /// Signed area by the shoelace formula; positive for clockwise corners in
  /// image coordinates (y down).
  double get area {
    final c = corners;
    var sum = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = c[i];
      final b = c[(i + 1) % 4];
      sum += a.x * b.y - b.x * a.y;
    }
    return sum / 2;
  }

  /// Whether every corner turns the same way, so no edge crosses another.
  bool get isConvex {
    final c = corners;
    int? sign;
    for (var i = 0; i < 4; i++) {
      final a = c[i];
      final b = c[(i + 1) % 4];
      final d = c[(i + 2) % 4];
      final cross = (b.x - a.x) * (d.y - b.y) - (b.y - a.y) * (d.x - b.x);
      if (cross == 0) continue;
      final s = cross.sign.toInt();
      if (sign == null) {
        sign = s;
      } else if (s != sign) {
        return false;
      }
    }
    return true;
  }

  /// Axis-aligned bounding box.
  Rectangle<double> get bounds {
    final c = corners;
    final xs = c.map((p) => p.x);
    final ys = c.map((p) => p.y);
    final left = xs.reduce(min);
    final top = ys.reduce(min);
    return Rectangle(left, top, xs.reduce(max) - left, ys.reduce(max) - top);
  }

  @override
  String toString() => 'Quad($topLeft, $topRight, $bottomRight, $bottomLeft)';
}

/// The MRZ's two lines located in an upright image: an oriented rectangle
/// around both, plus the spacing between them.
class MrzLocation {
  const MrzLocation({
    required this.origin,
    required this.direction,
    required this.width,
    required this.height,
    required this.linePitch,
  });

  /// Top-left corner of the block.
  final Point<double> origin;

  /// Unit vector along the text, reading direction.
  final Point<double> direction;

  /// Extent along [direction], in pixels.
  final double width;

  /// Extent across [direction] (top of line 1 to bottom of line 2).
  final double height;

  /// Distance between the two lines' centres.
  final double linePitch;

  /// Unit vector across the text, pointing down the page.
  Point<double> get down => Point(-direction.y, direction.x);

  /// Pixels per millimetre, from the block's width unless that is clearly
  /// truncated, in which case from the line pitch.
  ///
  /// The width spans hundreds of pixels and is the precise measure, but ML
  /// Kit drops filler characters from long `<<<<` runs and sometimes with them
  /// the end of a line's box, so it can come out too short. The pitch does not
  /// depend on what was read, but spans only a couple of dozen pixels and is
  /// distorted by perspective, so it is used only when it says the width is
  /// short by more than [_truncationTolerance].
  double get pxPerMm {
    final fromWidth = width / mrzWidthMm;
    final fromPitch = linePitch / mrzLinePitchMm;
    return fromPitch > fromWidth * (1 + _truncationTolerance)
        ? fromPitch
        : fromWidth;
  }
}

/// How much shorter than the pitch predicts the MRZ block may measure before
/// it is judged cut short (see [MrzLocation.pxPerMm]).
const _truncationTolerance = 0.1;

/// Locates the MRZ from the corner points of its two lines, given in upright
/// image coordinates, in any order.
///
/// Returns `null` when the block is not lying roughly horizontal — which is
/// what happens when the points were reported against a rotated buffer, or
/// when the two lines are not one above the other.
MrzLocation? locateMrz(List<List<Point<double>>> lines) {
  if (lines.length != 2 || lines.any((l) => l.length < 2)) return null;
  final all = lines.expand((l) => l).toList();

  final n = all.length;
  var mx = 0.0, my = 0.0;
  for (final p in all) {
    mx += p.x;
    my += p.y;
  }
  mx /= n;
  my /= n;

  // Principal axis of the point cloud: the text direction, since the block
  // is a dozen times wider than it is tall.
  var sxx = 0.0, sxy = 0.0, syy = 0.0;
  for (final p in all) {
    final dx = p.x - mx;
    final dy = p.y - my;
    sxx += dx * dx;
    sxy += dx * dy;
    syy += dy * dy;
  }
  final theta = 0.5 * atan2(2 * sxy, sxx - syy);
  var u = Point(cos(theta), sin(theta));
  if (u.x.abs() < u.y.abs()) return null; // more vertical than horizontal
  if (u.x < 0) u = Point(-u.x, -u.y);
  final v = Point(-u.y, u.x);

  double along(Point<double> p) => (p.x - mx) * u.x + (p.y - my) * u.y;
  double across(Point<double> p) => (p.x - mx) * v.x + (p.y - my) * v.y;

  final s = all.map(along);
  final t = all.map(across);
  final sMin = s.reduce(min), sMax = s.reduce(max);
  final tMin = t.reduce(min), tMax = t.reduce(max);
  final width = sMax - sMin;
  final height = tMax - tMin;
  if (width <= 0 || height <= 0 || width < 2 * height) return null;

  double centre(List<Point<double>> line) =>
      line.map(across).reduce((a, b) => a + b) / line.length;
  final pitch = (centre(lines[0]) - centre(lines[1])).abs();
  if (pitch <= 0) return null;

  return MrzLocation(
    origin: Point(mx + sMin * u.x + tMin * v.x, my + sMin * u.y + tMin * v.y),
    direction: u,
    width: width,
    height: height,
    linePitch: pitch,
  );
}

/// Where the page should be, given where its MRZ is, by the ICAO layout.
///
/// Extrapolates from the MRZ block along its own axes, so a passport that is
/// rotated in the frame yields a rotated estimate. Perspective is not
/// modelled; [refinePageEdges] corrects for it.
Quad estimatePageFromMrz(MrzLocation mrz) {
  final scale = mrz.pxPerMm;
  final left = -mrzSideMarginMm * scale;
  final right = left + pageWidthMm * scale;
  final bottom = mrz.height + mrzBottomMarginMm * scale;
  final top = bottom - pageHeightMm * scale;

  final u = mrz.direction;
  final v = mrz.down;
  final o = mrz.origin;
  Point<double> at(double s, double t) =>
      Point(o.x + u.x * s + v.x * t, o.y + u.y * s + v.y * t);

  return Quad(
    at(left, top),
    at(right, top),
    at(right, bottom),
    at(left, bottom),
  );
}

/// 8-bit luminance of every pixel of an image, row-major.
class Luminance {
  Luminance(imglib.Image image)
    : width = image.width,
      height = image.height,
      _data = _luminanceOf(image);

  final int width;
  final int height;
  final Uint8List _data;

  static Uint8List _luminanceOf(imglib.Image image) {
    final rgb = _rgbBytes(image);
    final out = Uint8List(image.width * image.height);
    for (var i = 0, j = 0; i < out.length; i++, j += 3) {
      out[i] = (rgb[j] * 299 + rgb[j + 1] * 587 + rgb[j + 2] * 114) ~/ 1000;
    }
    return out;
  }

  /// Luminance of the pixel containing the continuous point ([x], [y]) —
  /// pixel `i` spans `[i, i + 1)` — or `null` outside the image.
  int? at(double x, double y) {
    final xi = x.floor();
    final yi = y.floor();
    if (xi < 0 || yi < 0 || xi >= width || yi >= height) return null;
    return _data[yi * width + xi];
  }
}

/// Packed RGB bytes of [image], converting if it is stored differently.
Uint8List _rgbBytes(imglib.Image image) {
  if (image.format == imglib.Format.uint8 && image.numChannels == 3) {
    return image.toUint8List();
  }
  return image
      .convert(format: imglib.Format.uint8, numChannels: 3)
      .toUint8List();
}

/// Search distance around each predicted edge, in millimetres, inward and
/// outward. The bottom edge sits only [mrzBottomMarginMm] beyond the MRZ, so
/// its inward reach is kept short of the glyphs.
const _edgeBandsMm = [
  (inward: 12.0, outward: 12.0), // top: the longest extrapolation
  (inward: 10.0, outward: 10.0), // right
  (inward: 3.0, outward: 8.0), // bottom
  (inward: 10.0, outward: 10.0), // left
];

/// Half the distance across an edge that the luminance step is measured
/// over, in pixels.
const _gradientStepPx = 2.0;

/// Smallest median luminance step (0–255) that counts as an edge.
const _minEdgeContrast = 10;

/// Samples per half-edge. Spread over the middle 70 % of the edge so the
/// neighbouring edges' own uncertainty does not enter the window.
const _samplesPerHalf = 24;
const _sampleSpan = (0.15, 0.85);

/// Largest angle, in degrees, a refined edge may deviate from its prediction
/// before it is judged a false match and the prediction kept.
const _maxEdgeTiltDegrees = 8.0;

/// Snaps the edges of [prior] to the strongest luminance edges nearby.
///
/// Each edge of the estimate is split in two halves; each half is slid along
/// its outward normal within a band and settles on the outermost offset whose
/// median luminance step along the half is at least half the strongest found
/// and above [_minEdgeContrast]. The page boundary is by definition the
/// outermost edge, so this ignores printed rules and banners just inside it.
/// A half that finds no edge (a page on a background of the same brightness,
/// or the fold of the passport) keeps its predicted position. The refined
/// lines are intersected to give the corners.
///
/// Returns [prior] unchanged when the refined shape is not a plausible page:
/// not convex, or its area more than 40 % away from the prediction.
Quad refinePageEdges(Luminance image, Quad prior) {
  final pxPerMm = prior.width / pageWidthMm;
  final priorCorners = prior.corners;
  final lines = <_Line>[];

  for (var i = 0; i < 4; i++) {
    final a = priorCorners[i];
    final b = priorCorners[(i + 1) % 4];
    final len = a.distanceTo(b);
    if (len == 0) return prior;
    final e = Point((b.x - a.x) / len, (b.y - a.y) / len);
    final normal = Point(e.y, -e.x); // outward for clockwise corners
    final band = _edgeBandsMm[i];
    final inward = max(4, (band.inward * pxPerMm).round());
    final outward = max(4, (band.outward * pxPerMm).round());

    Point<double> along(double s) =>
        Point(a.x + e.x * len * s, a.y + e.y * len * s);
    final halves = [(_sampleSpan.$1, 0.5), (0.5, _sampleSpan.$2)];
    final anchors = <Point<double>>[];
    for (final (s0, s1) in halves) {
      final samples = List.generate(
        _samplesPerHalf,
        (k) => along(s0 + (s1 - s0) * (k + 0.5) / _samplesPerHalf),
      );
      final offset = _bestOffset(image, samples, normal, -inward, outward);
      final mid = along((s0 + s1) / 2);
      anchors.add(Point(mid.x + normal.x * offset, mid.y + normal.y * offset));
    }

    var line = _Line.through(anchors[0], anchors[1]);
    if (line == null || line.angleTo(e) > _maxEdgeTiltDegrees * pi / 180) {
      line = _Line.through(a, b)!;
    }
    lines.add(line);
  }

  final corners = <Point<double>>[];
  for (var i = 0; i < 4; i++) {
    // Corner i is where edge i-1 (ending there) meets edge i (starting there).
    final p = lines[(i + 3) % 4].intersect(lines[i]);
    if (p == null) return prior;
    corners.add(p);
  }
  final refined = Quad(corners[0], corners[1], corners[2], corners[3]);
  if (!refined.isConvex) return prior;
  final ratio = refined.area / prior.area;
  if (ratio < 0.6 || ratio > 1.4) return prior;
  return refined;
}

/// The offset along [normal], between [minOffset] and [maxOffset] pixels,
/// where [samples] cross the strongest luminance edge; `0` when none is
/// found.
double _bestOffset(
  Luminance image,
  List<Point<double>> samples,
  Point<double> normal,
  int minOffset,
  int maxOffset,
) {
  final count = maxOffset - minOffset + 1;
  final scores = List<int>.filled(count, 0);
  final steps = List<int>.filled(samples.length, 0);
  var best = 0;

  for (var i = 0; i < count; i++) {
    final d = (minOffset + i).toDouble();
    var valid = 0;
    for (final p in samples) {
      final cx = p.x + normal.x * d;
      final cy = p.y + normal.y * d;
      final outer = image.at(
        cx + normal.x * _gradientStepPx,
        cy + normal.y * _gradientStepPx,
      );
      final inner = image.at(
        cx - normal.x * _gradientStepPx,
        cy - normal.y * _gradientStepPx,
      );
      if (outer == null || inner == null) continue;
      steps[valid++] = (outer - inner).abs();
    }
    if (valid * 2 < samples.length) continue;
    final sorted = steps.sublist(0, valid)..sort();
    final score = sorted[valid ~/ 2];
    scores[i] = score;
    if (score > best) best = score;
  }
  if (best < _minEdgeContrast) return 0;

  // Outermost run of qualifying offsets, then the centre of mass of the
  // response within it: a sharp edge scores the same for every offset within
  // [_gradientStepPx] of it, and the middle of that plateau is the edge.
  final floor = max(_minEdgeContrast, best ~/ 2);
  var i = count - 1;
  while (i >= 0 && scores[i] < floor) {
    i--;
  }
  var weightSum = 0.0;
  var weightedOffset = 0.0;
  while (i >= 0 && scores[i] >= floor) {
    final w = (scores[i] - floor + 1).toDouble();
    weightSum += w;
    weightedOffset += w * (minOffset + i);
    i--;
  }
  return weightedOffset / weightSum;
}

/// A line in implicit form `a·x + b·y = c` with unit normal (a, b).
class _Line {
  const _Line(this.a, this.b, this.c);

  final double a;
  final double b;
  final double c;

  static _Line? through(Point<double> p, Point<double> q) {
    final dx = q.x - p.x;
    final dy = q.y - p.y;
    final len = sqrt(dx * dx + dy * dy);
    if (len < 1e-9) return null;
    final a = -dy / len;
    final b = dx / len;
    return _Line(a, b, a * p.x + b * p.y);
  }

  /// Angle, in radians, between this line and the unit direction [e].
  double angleTo(Point<double> e) {
    // The direction of this line is (b, -a); compare via the dot product.
    final dot = (b * e.x - a * e.y).abs().clamp(0.0, 1.0);
    return acos(dot);
  }

  Point<double>? intersect(_Line o) {
    final det = a * o.b - o.a * b;
    if (det.abs() < 1e-9) return null;
    return Point((c * o.b - o.c * b) / det, (a * o.c - o.a * c) / det);
  }
}

/// Moves every edge of [quad] inward by [px] pixels.
///
/// The detected edge runs along the boundary pixels, so sampling exactly on
/// it blends a sliver of background into the outermost row and column of
/// the rectified page. A small inset keeps the output pure page.
Quad insetQuad(Quad quad, double px) {
  final c = quad.corners;
  final lines = <_Line>[];
  for (var i = 0; i < 4; i++) {
    final line = _Line.through(c[i], c[(i + 1) % 4]);
    if (line == null) return quad;
    // (a, b) = (-dy, dx) is the unit normal; for clockwise corners in image
    // coordinates it points into the quad, so adding moves the line inward.
    lines.add(_Line(line.a, line.b, line.c + px));
  }
  final out = <Point<double>>[];
  for (var i = 0; i < 4; i++) {
    final p = lines[(i + 3) % 4].intersect(lines[i]);
    if (p == null) return quad;
    out.add(p);
  }
  final inset = Quad(out[0], out[1], out[2], out[3]);
  return inset.isConvex && inset.area > 0 ? inset : quad;
}

/// Whether [quad] can be a page seen in an image of [width] × [height]: it
/// must be convex and mostly inside the image.
///
/// A passport that slightly overhangs the frame is still cropped — the
/// missing strip comes out black — but one that is mostly outside means the
/// MRZ was misplaced, and the caller should fall back to the scan area.
bool isPlausiblePage(Quad quad, int width, int height) {
  if (!quad.isConvex || quad.area <= 0) return false;
  final b = quad.bounds;
  final inside = b.intersection(
    Rectangle(0.0, 0.0, width.toDouble(), height.toDouble()),
  );
  if (inside == null) return false;
  final coverage = inside.width * inside.height / (b.width * b.height);
  return coverage >= 0.75;
}

/// Size of the rectified page for a [quad] that measures as it does in the
/// source image: as wide as the quad, at most [maxWidth], with the ICAO page
/// aspect ratio.
({int width, int height}) rectifiedSize(Quad quad, {int? maxWidth}) {
  var width = max(2, quad.width.round());
  if (maxWidth != null) width = min(width, maxWidth);
  return (width: width, height: max(2, (width / passportAspectRatio).round()));
}

/// [quad] with every coordinate multiplied by [factor].
Quad scaleQuad(Quad quad, double factor) {
  Point<double> s(Point<double> p) => Point(p.x * factor, p.y * factor);
  return Quad(
    s(quad.topLeft),
    s(quad.topRight),
    s(quad.bottomRight),
    s(quad.bottomLeft),
  );
}

/// Maps [quad] in [src] onto an upright [width] × [height] image by a
/// perspective transform with bilinear sampling. Pixels that fall outside
/// [src] come out black.
imglib.Image warpQuad(
  imglib.Image src,
  Quad quad, {
  required int width,
  required int height,
}) {
  final h = homography(
    from: [
      const Point(0.0, 0.0),
      Point(width.toDouble(), 0.0),
      Point(width.toDouble(), height.toDouble()),
      Point(0.0, height.toDouble()),
    ],
    to: quad.corners,
  );

  final rgb = _rgbBytes(src);
  final sw = src.width;
  final sh = src.height;
  final out = Uint8List(width * height * 3);

  int sample(int x, int y, int ch) => rgb[(y * sw + x) * 3 + ch];

  var o = 0;
  for (var y = 0; y < height; y++) {
    final dy = y + 0.5;
    for (var x = 0; x < width; x++, o += 3) {
      final dx = x + 0.5;
      final w = h[6] * dx + h[7] * dy + h[8];
      if (w.abs() < 1e-12) continue;
      // Source pixel centres sit at integer + 0.5.
      final sx = (h[0] * dx + h[1] * dy + h[2]) / w - 0.5;
      final sy = (h[3] * dx + h[4] * dy + h[5]) / w - 0.5;
      if (sx < 0 || sy < 0 || sx > sw - 1 || sy > sh - 1) continue;
      final x0 = sx.floor();
      final y0 = sy.floor();
      final x1 = min(x0 + 1, sw - 1);
      final y1 = min(y0 + 1, sh - 1);
      final fx = sx - x0;
      final fy = sy - y0;
      for (var ch = 0; ch < 3; ch++) {
        final top = sample(x0, y0, ch) * (1 - fx) + sample(x1, y0, ch) * fx;
        final bottom = sample(x0, y1, ch) * (1 - fx) + sample(x1, y1, ch) * fx;
        out[o + ch] = (top * (1 - fy) + bottom * fy).round().clamp(0, 255);
      }
    }
  }
  return imglib.Image.fromBytes(
    width: width,
    height: height,
    bytes: out.buffer,
    numChannels: 3,
  );
}

/// Applies the row-major 3×3 homography [h] to [p].
Point<double> applyHomography(List<double> h, Point<double> p) {
  final w = h[6] * p.x + h[7] * p.y + h[8];
  return Point(
    (h[0] * p.x + h[1] * p.y + h[2]) / w,
    (h[3] * p.x + h[4] * p.y + h[5]) / w,
  );
}

/// The 3×3 homography (row-major) taking each of the four [from] points to
/// the corresponding [to] point.
List<double> homography({
  required List<Point<double>> from,
  required List<Point<double>> to,
}) {
  // Eight equations in the eight unknowns h0..h7 (h8 = 1).
  final m = List.generate(8, (_) => List<double>.filled(9, 0));
  for (var i = 0; i < 4; i++) {
    final x = from[i].x, y = from[i].y;
    final u = to[i].x, v = to[i].y;
    m[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u];
    m[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v];
  }
  // Gaussian elimination with partial pivoting.
  for (var col = 0; col < 8; col++) {
    var pivot = col;
    for (var r = col + 1; r < 8; r++) {
      if (m[r][col].abs() > m[pivot][col].abs()) pivot = r;
    }
    if (m[pivot][col].abs() < 1e-12) {
      throw ArgumentError('degenerate quadrilateral');
    }
    if (pivot != col) {
      final t = m[col];
      m[col] = m[pivot];
      m[pivot] = t;
    }
    final p = m[col][col];
    for (var k = col; k < 9; k++) {
      m[col][k] /= p;
    }
    for (var r = 0; r < 8; r++) {
      if (r == col) continue;
      final f = m[r][col];
      if (f == 0) continue;
      for (var k = col; k < 9; k++) {
        m[r][k] -= f * m[col][k];
      }
    }
  }
  return [for (var r = 0; r < 8; r++) m[r][8], 1.0];
}
