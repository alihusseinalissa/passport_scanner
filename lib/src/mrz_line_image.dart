import 'dart:math';
import 'dart:typed_data';

import 'package:camerawesome/camerawesome_plugin.dart'
    show InputAnalysisImageFormat;
import 'package:image/image.dart' as imglib;

import 'frame_crop.dart';
import 'passport_edges.dart';

/// An 8-bit grayscale image, row-major. Holds only plain data, so it can be
/// handed to `compute` and to the platform channel.
class GrayImage {
  GrayImage(this.width, this.height, [Uint8List? bytes])
    : bytes = bytes ?? Uint8List(width * height),
      assert(bytes == null || bytes.length == width * height);

  /// Luminance of [image], or of the part of it inside [region].
  factory GrayImage.fromImage(imglib.Image image, [Rectangle<int>? region]) {
    final r = region ?? Rectangle(0, 0, image.width, image.height);
    final rgb = image.format == imglib.Format.uint8 && image.numChannels == 3
        ? image.toUint8List()
        : image
              .convert(format: imglib.Format.uint8, numChannels: 3)
              .toUint8List();
    final out = GrayImage(r.width, r.height);
    var o = 0;
    for (var y = r.top; y < r.top + r.height; y++) {
      var j = (y * image.width + r.left) * 3;
      for (var x = 0; x < r.width; x++, j += 3) {
        out.bytes[o++] =
            (rgb[j] * 299 + rgb[j + 1] * 587 + rgb[j + 2] * 114) ~/ 1000;
      }
    }
    return out;
  }

  final int width;
  final int height;
  final Uint8List bytes;

  /// Bilinear sample at the continuous point ([x], [y]) — pixel `i` spans
  /// `[i, i + 1)` — with the edge pixels repeated outside the image.
  double sample(double x, double y) {
    var fx = x - 0.5;
    var fy = y - 0.5;
    if (fx < 0) fx = 0;
    if (fy < 0) fy = 0;
    if (fx > width - 1) fx = width - 1.0;
    if (fy > height - 1) fy = height - 1.0;
    final x0 = fx.floor();
    final y0 = fy.floor();
    final x1 = x0 + 1 < width ? x0 + 1 : x0;
    final y1 = y0 + 1 < height ? y0 + 1 : y0;
    final ax = fx - x0;
    final ay = fy - y0;
    final top = bytes[y0 * width + x0] * (1 - ax) + bytes[y0 * width + x1] * ax;
    final bottom =
        bytes[y1 * width + x0] * (1 - ax) + bytes[y1 * width + x1] * ax;
    return top * (1 - ay) + bottom * ay;
  }

  /// This image as a single-channel `package:image` image (for encoding).
  imglib.Image toImage() => imglib.Image.fromBytes(
    width: width,
    height: height,
    bytes: bytes.buffer,
    bytesOffset: bytes.offsetInBytes,
    numChannels: 1,
  );
}

/// The part of [frame] inside [uprightRect] — given in the upright frame's
/// coordinates — as luminance, upright.
///
/// Reads the raw buffer directly (the Y plane of NV21, or BGRA converted per
/// pixel), so the frame is never decoded whole.
GrayImage grayRegionOfFrame(RawFrame frame, Rectangle<int> uprightRect) {
  final w = frame.width;
  final h = frame.height;
  final degrees = frame.uprightDegrees;
  final bgra = frame.format == InputAnalysisImageFormat.bgra8888;
  final bytes = frame.bytes;
  final stride = frame.bytesPerRow;
  final out = GrayImage(uprightRect.width, uprightRect.height);
  var o = 0;
  for (
    var uy = uprightRect.top;
    uy < uprightRect.top + uprightRect.height;
    uy++
  ) {
    for (
      var ux = uprightRect.left;
      ux < uprightRect.left + uprightRect.width;
      ux++
    ) {
      // Inverse of `uprightPoint`, for whole pixels.
      final int x, y;
      switch (degrees) {
        case 90:
          x = uy;
          y = h - 1 - ux;
        case 180:
          x = w - 1 - ux;
          y = h - 1 - uy;
        case 270:
          x = w - 1 - uy;
          y = ux;
        default:
          x = ux;
          y = uy;
      }
      if (bgra) {
        final i = y * stride + x * 4;
        out.bytes[o++] =
            (bytes[i] * 114 + bytes[i + 1] * 587 + bytes[i + 2] * 299) ~/ 1000;
      } else {
        out.bytes[o++] = bytes[y * w + x];
      }
    }
  }
  return out;
}

/// An oriented rectangle of a source image holding both MRZ lines and some
/// margin around them.
class BandRegion {
  const BandRegion({
    required this.origin,
    required this.direction,
    required this.width,
    required this.height,
  });

  /// Top-left corner, in source pixels.
  final Point<double> origin;

  /// Unit vector along the text.
  final Point<double> direction;

  /// Extent along [direction], in source pixels.
  final double width;

  /// Extent across [direction], in source pixels.
  final double height;

  /// Unit vector across the text, pointing down the page.
  Point<double> get down => Point(-direction.y, direction.x);

  Point<double> get centre => Point(
    origin.x + direction.x * width / 2 + down.x * height / 2,
    origin.y + direction.y * width / 2 + down.y * height / 2,
  );

  /// The four corners, clockwise from [origin].
  List<Point<double>> get corners {
    final u = direction, v = down;
    return [
      origin,
      Point(origin.x + u.x * width, origin.y + u.y * width),
      Point(
        origin.x + u.x * width + v.x * height,
        origin.y + u.y * width + v.y * height,
      ),
      Point(origin.x + v.x * height, origin.y + v.y * height),
    ];
  }

  /// The same rectangle seen from an image whose origin is at [offset].
  BandRegion shifted(Point<num> offset) => BandRegion(
    origin: Point(origin.x - offset.x, origin.y - offset.y),
    direction: direction,
    width: width,
    height: height,
  );

  /// Whole-pixel bounding box, grown by [pad] and clipped to an image of
  /// [imageWidth] × [imageHeight]; `null` if nothing of it is inside.
  Rectangle<int>? boundsIn(int imageWidth, int imageHeight, {int pad = 2}) {
    final c = corners;
    final left = max(0, c.map((p) => p.x).reduce(min).floor() - pad);
    final top = max(0, c.map((p) => p.y).reduce(min).floor() - pad);
    final right = min(imageWidth, c.map((p) => p.x).reduce(max).ceil() + pad);
    final bottom = min(imageHeight, c.map((p) => p.y).reduce(max).ceil() + pad);
    if (right - left < 2 || bottom - top < 2) return null;
    return Rectangle(left, top, right - left, bottom - top);
  }
}

/// Characters of margin left on each side of the MRZ, beyond the 44 the
/// lines are known to hold.
const _sideMarginChars = 3.0;

/// How much further than the measured shortfall a truncated MRZ is extended.
/// The shortfall comes from the line pitch, a short and noisy measure.
const _truncationSlack = 1.6;

/// Margin above and below the two lines, in line heights.
const _verticalMargin = 0.7;

/// Width, in pixels, of one MRZ character in a prepared band. The model was
/// tested on lines of this scale (see `TESSERACT_MODEL_TEST.md`), and the
/// pixel constants below assume it.
const preparedCharPitch = 40.0;

/// The band to cut around [mrz], and the scale (output pixels per source
/// pixel) that brings its characters to [preparedCharPitch].
///
/// ML Kit drops filler characters from long `<<<<` runs and with them the
/// end of a line's box, so the band is as wide as the 44 characters should be
/// by the MRZ's own scale, extended on both sides since which end was cut is
/// unknown, plus a margin.
({BandRegion region, double scale}) bandAround(MrzLocation mrz) {
  final pxPerMm = mrz.pxPerMm;
  final pitch = pxPerMm * mrzWidthMm / 44;
  final missing = max(0.0, pxPerMm * mrzWidthMm - mrz.width);
  final side = _truncationSlack * missing + _sideMarginChars * pitch;
  final lineHeight = max(mrz.height - mrz.linePitch, pitch * 0.8);
  final vertical = _verticalMargin * lineHeight;
  final u = mrz.direction, v = mrz.down;
  return (
    region: BandRegion(
      origin: Point(
        mrz.origin.x - u.x * side - v.x * vertical,
        mrz.origin.y - u.y * side - v.y * vertical,
      ),
      direction: u,
      width: mrz.width + 2 * side,
      height: mrz.height + 2 * vertical,
    ),
    scale: preparedCharPitch / pitch,
  );
}

/// The two MRZ lines cut out of an image, ready for the recognizer.
class MrzLineImages {
  const MrzLineImages(this.lines, this.angle);

  /// Upper line first. Dark text on white, lighting evened out.
  final List<GrayImage> lines;

  /// Residual tilt of the text found inside the band, in degrees.
  final double angle;
}

/// Widest band prepared, in pixels; wider requests are scaled down to it.
const _maxBandWidth = 2600;

/// Width of the copy the tilt is measured on.
const _tiltWidth = 500;

/// Largest residual tilt searched for, in degrees.
const _maxTilt = 6.0;

/// Side of the black-hat window. About half a character: wider than any
/// stroke, narrower than the gap between lines.
const _blackHatWindow = 21;

/// White border added around each line.
const _border = 24;

/// How a line's ends are found (see [_cutLine]): half-width of the smoothing
/// of the column profile, the share of a well-inked column that counts as
/// ink, and the gap, in characters, that ends the line.
///
/// Set on camera frames recorded on a phone: with the earlier, looser values
/// (6, 0.18 and about 1.3 characters) half as many of them read correctly.
const _columnSmoothing = 10;
const _inkThreshold = 0.3;
const _endGapChars = 0.9;

/// Cuts the two MRZ lines out of [source].
///
/// [region] is where the lines are; [scale] is output pixels per source
/// pixel, chosen so that a character comes out about [preparedCharPitch]
/// wide. The band is straightened (the residual tilt inside [region] is
/// measured from its row profile), lighting is evened out with a black-hat
/// filter, and each line is cut to its text.
///
/// Returns `null` when two lines cannot be told apart.
///
/// A top-level function of plain data, so it can run under `compute`.
MrzLineImages? prepareMrzLines(
  GrayImage source,
  BandRegion region,
  double scale,
) {
  // Width of a character in the prepared band; less than asked for when the
  // band had to be scaled down to fit.
  var pitch = preparedCharPitch;
  if (region.width * scale > _maxBandWidth) {
    pitch *= _maxBandWidth / region.width / scale;
    scale = _maxBandWidth / region.width;
  }
  if (region.width * scale < 200 || region.height * scale < 20) return null;

  final tiltScale = min(scale, _tiltWidth / region.width);
  final small = _warp(source, region, tiltScale);
  final angle = _tilt(
    _blackHat(small, max(3, (_blackHatWindow * tiltScale / scale).round() | 1)),
  );

  final band = _warp(source, _rotated(region, angle), scale);
  final ink = _blackHat(band, _blackHatWindow);

  final rows = _smooth(_rowMeans(ink, 0, ink.width), 2);
  final two = _twoLines(rows);
  if (two == null) return null;

  final lines = <GrayImage>[];
  for (final (y0, y1) in two) {
    final line = _cutLine(ink, y0, y1, pitch);
    if (line == null) return null;
    lines.add(line);
  }
  return MrzLineImages(lines, angle);
}

/// [region] turned by [degrees] (clockwise on screen) about its centre.
BandRegion _rotated(BandRegion region, double degrees) {
  if (degrees == 0) return region;
  final a = degrees * pi / 180;
  final u = region.direction;
  final d = Point(u.x * cos(a) - u.y * sin(a), u.x * sin(a) + u.y * cos(a));
  final v = Point(-d.y, d.x);
  final c = region.centre;
  return BandRegion(
    origin: Point(
      c.x - d.x * region.width / 2 - v.x * region.height / 2,
      c.y - d.y * region.width / 2 - v.y * region.height / 2,
    ),
    direction: d,
    width: region.width,
    height: region.height,
  );
}

/// Resamples [region] of [source] to an upright image at [scale] output
/// pixels per source pixel. When shrinking, each output pixel averages
/// several samples so that thin strokes are not skipped.
GrayImage _warp(GrayImage source, BandRegion region, double scale) {
  final w = max(1, (region.width * scale).round());
  final h = max(1, (region.height * scale).round());
  final out = GrayImage(w, h);
  final u = region.direction, v = region.down, o = region.origin;
  final n = scale >= 0.75 ? 1 : (0.75 / scale).ceil();
  final step = 1 / scale;
  var i = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var sum = 0.0;
      for (var sy = 0; sy < n; sy++) {
        final t = (y + (sy + 0.5) / n) * step;
        for (var sx = 0; sx < n; sx++) {
          final s = (x + (sx + 0.5) / n) * step;
          sum += source.sample(
            o.x + u.x * s + v.x * t,
            o.y + u.y * s + v.y * t,
          );
        }
      }
      out.bytes[i++] = (sum / (n * n)).round().clamp(0, 255);
    }
  }
  return out;
}

/// Running maximum (or minimum) of [line] over a window of radius [r],
/// clipped at the ends, in linear time (van Herk / Gil–Werman).
void _slide(
  Uint8List line,
  int n,
  int r,
  bool isMax,
  Uint8List padded,
  Uint8List g,
  Uint8List h,
) {
  final k = 2 * r + 1;
  final m = n + 2 * r;
  final neutral = isMax ? 0 : 255;
  for (var i = 0; i < r; i++) {
    padded[i] = neutral;
    padded[m - 1 - i] = neutral;
  }
  for (var i = 0; i < n; i++) {
    padded[i + r] = line[i];
  }
  for (var i = 0; i < m; i++) {
    final p = padded[i];
    if (i % k == 0) {
      g[i] = p;
    } else {
      final q = g[i - 1];
      g[i] = isMax ? (p > q ? p : q) : (p < q ? p : q);
    }
  }
  for (var i = m - 1; i >= 0; i--) {
    final p = padded[i];
    if (i == m - 1 || (i + 1) % k == 0) {
      h[i] = p;
    } else {
      final q = h[i + 1];
      h[i] = isMax ? (p > q ? p : q) : (p < q ? p : q);
    }
  }
  for (var j = 0; j < n; j++) {
    final a = h[j], b = g[j + k - 1];
    line[j] = isMax ? (a > b ? a : b) : (a < b ? a : b);
  }
}

/// Square maximum (or minimum) filter of side [window], separably.
GrayImage _extreme(GrayImage src, int window, bool isMax) {
  final r = window ~/ 2;
  final w = src.width, hgt = src.height;
  final out = GrayImage(w, hgt, Uint8List.fromList(src.bytes));
  final longest = max(w, hgt);
  final line = Uint8List(longest);
  final padded = Uint8List(longest + 2 * r);
  final g = Uint8List(longest + 2 * r);
  final h = Uint8List(longest + 2 * r);
  for (var y = 0; y < hgt; y++) {
    final row = Uint8List.sublistView(out.bytes, y * w, (y + 1) * w);
    _slide(row, w, r, isMax, padded, g, h);
  }
  for (var x = 0; x < w; x++) {
    for (var y = 0; y < hgt; y++) {
      line[y] = out.bytes[y * w + x];
    }
    _slide(line, hgt, r, isMax, padded, g, h);
    for (var y = 0; y < hgt; y++) {
      out.bytes[y * w + x] = line[y];
    }
  }
  return out;
}

/// Black-hat of [src]: what a closing (maximum, then minimum, over a
/// [window] square) adds to it. Dark strokes narrower than the window come
/// out bright; the paper, shadows and slow lighting changes come out black.
GrayImage _blackHat(GrayImage src, int window) {
  final closed = _extreme(_extreme(src, window, true), window, false);
  final out = closed.bytes;
  for (var i = 0; i < out.length; i++) {
    final d = out[i] - src.bytes[i];
    out[i] = d < 0 ? 0 : d;
  }
  return closed;
}

/// The tilt of the text in [ink], in degrees: the shear at which its rows
/// separate most sharply into text and gap.
double _tilt(GrayImage ink) {
  double score(double degrees) {
    final slope = tan(degrees * pi / 180);
    final w = ink.width, h = ink.height;
    final sums = Float64List(h);
    final cx = w / 2;
    for (var x = 0; x < w; x++) {
      final shift = -(x + 0.5 - cx) * slope;
      final whole = shift.floor();
      final frac = shift - whole;
      for (var y = 0; y < h; y++) {
        final v = ink.bytes[y * w + x];
        if (v == 0) continue;
        final r = y + whole;
        if (r >= 0 && r < h) sums[r] += v * (1 - frac);
        if (r + 1 >= 0 && r + 1 < h) sums[r + 1] += v * frac;
      }
    }
    var mean = 0.0;
    for (final s in sums) {
      mean += s;
    }
    mean /= h;
    var variance = 0.0;
    for (final s in sums) {
      variance += (s - mean) * (s - mean);
    }
    return variance;
  }

  var best = 0.0;
  var bestScore = score(0);
  for (var a = -_maxTilt; a <= _maxTilt + 1e-9; a += 0.5) {
    final s = score(a);
    if (s > bestScore) {
      bestScore = s;
      best = a;
    }
  }
  final coarse = best;
  for (var d = -0.4; d <= 0.4 + 1e-9; d += 0.1) {
    final s = score(coarse + d);
    if (s > bestScore) {
      bestScore = s;
      best = coarse + d;
    }
  }
  return (best * 10).round() / 10;
}

/// Mean of each row of [img] between columns [x0] and [x1].
List<double> _rowMeans(GrayImage img, int x0, int x1) => [
  for (var y = 0; y < img.height; y++)
    () {
      var sum = 0;
      for (var x = x0; x < x1; x++) {
        sum += img.bytes[y * img.width + x];
      }
      return sum / (x1 - x0);
    }(),
];

/// Mean of each column of [img] between rows [y0] and [y1].
List<double> _columnMeans(GrayImage img, int y0, int y1) => [
  for (var x = 0; x < img.width; x++)
    () {
      var sum = 0;
      for (var y = y0; y < y1; y++) {
        sum += img.bytes[y * img.width + x];
      }
      return sum / (y1 - y0);
    }(),
];

/// Moving average of [v] over `2n + 1` values, fewer at the ends.
List<double> _smooth(List<double> v, int n) => [
  for (var i = 0; i < v.length; i++)
    () {
      final a = max(0, i - n), b = min(v.length, i + n + 1);
      var sum = 0.0;
      for (var j = a; j < b; j++) {
        sum += v[j];
      }
      return sum / (b - a);
    }(),
];

/// Stretches of [p] above [threshold], as half-open index ranges.
List<(int, int)> _runs(List<double> p, double threshold) {
  final out = <(int, int)>[];
  int? start;
  for (var i = 0; i <= p.length; i++) {
    final above = i < p.length && p[i] > threshold;
    if (above && start == null) {
      start = i;
    } else if (!above && start != null) {
      out.add((start, i));
      start = null;
    }
  }
  return out;
}

double _sum(List<double> p, int a, int b) {
  var s = 0.0;
  for (var i = a; i < b; i++) {
    s += p[i];
  }
  return s;
}

/// Shortest run of rows, in band pixels, that can be a line of text.
const _minLineRows = 12;

/// The rows of the two text lines, from the band's row profile of ink.
///
/// Among the runs of inked rows of similar height, the adjacent pair with the
/// most ink and the most alike heights wins — which leaves out a page edge,
/// a barcode or printed text above the MRZ. A run much taller than its
/// partner has swallowed a neighbour (a shadow line, the page edge) and is
/// cut back to its core.
List<(int, int)>? _twoLines(List<double> rows) {
  if (rows.isEmpty) return null;
  final peak = rows.reduce(max);
  if (peak <= 0) return null;
  var runs = _runs(
    rows,
    0.35 * peak,
  ).where((r) => r.$2 - r.$1 >= _minLineRows).toList();
  if (runs.length < 2) return null;

  final heights = runs.map((r) => r.$2 - r.$1).toList()
    ..sort((a, b) => b.compareTo(a));
  final top = heights.take(3).toList()..sort();
  final reference = top.length.isOdd
      ? top[top.length ~/ 2].toDouble()
      : (top[top.length ~/ 2 - 1] + top[top.length ~/ 2]) / 2;
  runs = runs.where((r) {
    final h = r.$2 - r.$1;
    return h >= 0.55 * reference && h <= 2.4 * reference;
  }).toList();
  if (runs.length < 2) return null;

  var two = [runs[runs.length - 2], runs[runs.length - 1]];
  var bestScore = -1.0;
  for (var i = 0; i < runs.length - 1; i++) {
    final a = runs[i], b = runs[i + 1];
    final ha = a.$2 - a.$1, hb = b.$2 - b.$1;
    if (b.$1 - a.$2 > 3 * max(ha, hb)) continue;
    final alike = min(ha, hb) / max(ha, hb);
    final score =
        (_sum(rows, a.$1, a.$2) + _sum(rows, b.$1, b.$2)) * alike * alike;
    if (score > bestScore) {
      bestScore = score;
      two = [a, b];
    }
  }

  final h = [two[0].$2 - two[0].$1, two[1].$2 - two[1].$1];
  for (var n = 0; n < 2; n++) {
    if (h[n] <= 1.35 * h[1 - n]) continue;
    final (y0, y1) = two[n];
    final segment = rows.sublist(y0, y1);
    final cores = _runs(segment, 0.6 * segment.reduce(max));
    if (cores.isEmpty) continue;
    var core = cores.first;
    for (final c in cores) {
      if (_sum(segment, c.$1, c.$2) > _sum(segment, core.$1, core.$2)) {
        core = c;
      }
    }
    final mid = y0 + (core.$1 + core.$2) ~/ 2;
    two[n] = (mid - h[1 - n] ~/ 2, mid + h[1 - n] ~/ 2);
  }
  return two;
}

/// Cuts the line whose glyphs span rows [y0]–[y1] out of [ink], trims it to
/// its text and returns it as dark text on white with a border.
///
/// The text is the longest stretch of inked columns with no gap wider than
/// about one character, which drops a dark bar or a page edge at either end.
GrayImage? _cutLine(GrayImage ink, int y0, int y1, double pitch) {
  y0 = max(0, y0);
  y1 = min(ink.height, y1);
  final h = y1 - y0;
  if (h < 2) return null;
  final pad = (0.45 * h).floor();
  final top = max(0, y0 - pad);
  final bottom = min(ink.height, y1 + pad);

  // The line is the longest stretch of inked columns. What lies beyond a
  // clear gap is not text: every one of an MRZ line's 44 places is printed,
  // so the page's edge, a fold or a thumb, about two characters away, must
  // not be handed to the recognizer, which reads it as an extra character.
  // The profile is smoothed and the threshold set well above the paper's
  // own pattern, or that pattern bridges the gap.
  final columns = _smooth(_columnMeans(ink, y0, y1), _columnSmoothing);
  final sorted = [...columns]..sort();
  final threshold = _inkThreshold * sorted[(sorted.length * 0.9).floor()];
  final gap = _endGapChars * pitch;
  (int, int)? best;
  int? start;
  var last = 0;
  for (var x = 0; x < columns.length + gap + 2; x++) {
    final inked = x < columns.length && columns[x] > threshold;
    if (inked) {
      start ??= x;
      last = x;
    } else if (start != null && x - last > gap) {
      if (best == null || last - start > best.$2 - best.$1) {
        best = (start, last);
      }
      start = null;
    }
  }
  if (best == null) return null;
  final x0 = max(0, best.$1 - h ~/ 2);
  final x1 = min(ink.width, best.$2 + h ~/ 2);
  final w = x1 - x0;
  if (w < 2) return null;

  // Stretch the ink to the full range, letting the brightest 1 % saturate,
  // then invert: dark text on white.
  final histogram = List<int>.filled(256, 0);
  for (var y = top; y < bottom; y++) {
    for (var x = x0; x < x1; x++) {
      histogram[ink.bytes[y * ink.width + x]]++;
    }
  }
  var cut = w * (bottom - top) ~/ 100;
  var hi = 255;
  while (hi > 0 && cut >= histogram[hi]) {
    cut -= histogram[hi];
    hi--;
  }
  var lo = 0;
  while (lo < 255 && histogram[lo] == 0) {
    lo++;
  }
  final lut = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    final v = hi > lo ? ((i - lo) * 255 / (hi - lo)).floor().clamp(0, 255) : i;
    lut[i] = 255 - v;
  }

  final out = GrayImage(w + 2 * _border, bottom - top + 2 * _border)
    ..bytes.fillRange(0, (w + 2 * _border) * (bottom - top + 2 * _border), 255);
  for (var y = top; y < bottom; y++) {
    var o = (y - top + _border) * out.width + _border;
    for (var x = x0; x < x1; x++) {
      out.bytes[o++] = lut[ink.bytes[y * ink.width + x]];
    }
  }
  return out;
}

/// The band around an MRZ, cut out of a live frame as luminance, with what
/// [prepareMrzLines] needs to work on it. Plain data, so it can cross to a
/// worker isolate without the frame it came from.
class LinePreparation {
  const LinePreparation(this.source, this.region, this.scale);

  /// Cuts the band around [mrz] — located in the upright frame — out of
  /// [frame]; `null` when none of it is inside the frame.
  static LinePreparation? fromFrame(RawFrame frame, MrzLocation mrz) {
    final sideways = frame.uprightDegrees == 90 || frame.uprightDegrees == 270;
    final band = bandAround(mrz);
    final bounds = band.region.boundsIn(
      sideways ? frame.height : frame.width,
      sideways ? frame.width : frame.height,
    );
    if (bounds == null) return null;
    return LinePreparation(
      grayRegionOfFrame(frame, bounds),
      band.region.shifted(bounds.topLeft),
      band.scale,
    );
  }

  /// As [fromFrame], for a decoded upright [image].
  static LinePreparation? fromImage(imglib.Image image, MrzLocation mrz) {
    final band = bandAround(mrz);
    final bounds = band.region.boundsIn(image.width, image.height);
    if (bounds == null) return null;
    return LinePreparation(
      GrayImage.fromImage(image, bounds),
      band.region.shifted(bounds.topLeft),
      band.scale,
    );
  }

  /// Rebuilds a request saved with [describe] and its [source] pixels, so a
  /// frame recorded on a device can be prepared again elsewhere.
  factory LinePreparation.restore(
    Map<String, dynamic> saved,
    Uint8List pixels,
  ) {
    double n(String key) => (saved[key] as num).toDouble();
    return LinePreparation(
      GrayImage(saved['width'] as int, saved['height'] as int, pixels),
      BandRegion(
        origin: Point(n('originX'), n('originY')),
        direction: Point(n('directionX'), n('directionY')),
        width: n('regionWidth'),
        height: n('regionHeight'),
      ),
      n('scale'),
    );
  }

  final GrayImage source;
  final BandRegion region;
  final double scale;

  /// Everything but the pixels of [source], as plain values.
  Map<String, Object> describe() => {
    'width': source.width,
    'height': source.height,
    'originX': region.origin.x,
    'originY': region.origin.y,
    'directionX': region.direction.x,
    'directionY': region.direction.y,
    'regionWidth': region.width,
    'regionHeight': region.height,
    'scale': scale,
  };
}

/// [prepareMrzLines] over a [LinePreparation]; a top-level function so it can
/// run under `compute`.
MrzLineImages? prepareLines(LinePreparation request) =>
    prepareMrzLines(request.source, request.region, request.scale);
