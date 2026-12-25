import 'dart:math' show Point, Rectangle, max;
import 'dart:typed_data';

import 'package:camerawesome/camerawesome_plugin.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as imglib;

import 'frame_crop.dart';
import 'mrz_line_image.dart';
import 'passport_edges.dart';
import 'scan_geometry.dart';

/// Everything needed to turn the frame that completed a scan into the JPEG
/// handed to `onScanned`. Plain data, so it can cross to a worker isolate.
class PageCaptureRequest {
  const PageCaptureRequest({
    required this.frame,
    required this.scanArea,
    required this.mrz,
    this.jpegQuality = 92,
  });

  /// The whole analysis frame.
  final RawFrame frame;

  /// The scan area in the upright frame; the fallback crop.
  final Rectangle<int> scanArea;

  /// Where the MRZ was read, in the upright frame, or `null` if unknown.
  final MrzLocation? mrz;

  final int jpegQuality;
}

/// How far inside the detected edge the rectified page starts, so that no
/// background is blended into its border. Under a third of a millimetre;
/// nothing printed on a passport sits that close to the edge.
const _edgeInsetMm = 0.3;

/// Renders the passport page from [request] as JPEG bytes.
///
/// When the MRZ is located, the page is found around it — predicted from the
/// ICAO layout, then snapped to the edges visible in the frame — and warped
/// to an upright rectangle with the page's aspect ratio, so the image holds
/// the document alone, without the surroundings the scan area let in. If the
/// MRZ is missing or the page found is implausible, the scan area is cropped
/// instead, as it was before edge detection existed.
///
/// A top-level function so it can run under `compute`.
Uint8List renderCapture(PageCaptureRequest request) {
  final image = request.frame.toUprightImage();
  final page = request.mrz == null
      ? null
      : renderPageJpeg(image, request.mrz!, quality: request.jpegQuality);
  if (page != null) return page;

  final r = request.scanArea.intersection(
    Rectangle(0, 0, image.width, image.height),
  );
  final out = r == null || r.width == 0 || r.height == 0
      ? image
      : imglib.copyCrop(
          image,
          x: r.left,
          y: r.top,
          width: r.width,
          height: r.height,
        );
  return imglib.encodeJpg(out, quality: request.jpegQuality);
}

/// Longest side, in pixels, of the image edge detection works on. Larger
/// images (gallery photos) are detected on a downscaled copy; the page is
/// still warped from the full-resolution pixels.
const _detectionMaxSide = 1600;

/// Widest rectified page produced from a still image. A 12-megapixel photo
/// would otherwise yield a 4 000-pixel page for a document 125 mm wide.
const _maxStillPageWidth = 2048;

/// Finds the page around [mrz] in the upright [image] and returns it as a
/// rectified JPEG, or `null` when no plausible page is found.
Uint8List? renderPageJpeg(
  imglib.Image image,
  MrzLocation mrz, {
  int quality = 92,
  int? maxWidth,
}) {
  final page = _locatePage(image, mrz);
  if (page == null) return null;
  final size = rectifiedSize(page, maxWidth: maxWidth);
  final inset = insetQuad(page, _edgeInsetMm * page.width / pageWidthMm);
  final out = warpQuad(image, inset, width: size.width, height: size.height);
  return imglib.encodeJpg(out, quality: quality);
}

Quad? _locatePage(imglib.Image image, MrzLocation mrz) {
  final prior = estimatePageFromMrz(mrz);
  final longest = max(image.width, image.height);
  final Quad refined;
  if (longest <= _detectionMaxSide) {
    refined = refinePageEdges(Luminance(image), prior);
  } else {
    final factor = _detectionMaxSide / longest;
    final small = imglib.copyResize(
      image,
      width: (image.width * factor).round(),
      height: (image.height * factor).round(),
      interpolation: imglib.Interpolation.average,
    );
    final scale = small.width / image.width;
    refined = scaleQuad(
      refinePageEdges(Luminance(small), scaleQuad(prior, scale)),
      1 / scale,
    );
  }
  return isPlausiblePage(refined, image.width, image.height) ? refined : null;
}

/// A still image and where ML Kit read the MRZ in it. Plain data, so it can
/// cross to a worker isolate.
class StillPageRequest {
  const StillPageRequest({
    required this.bytes,
    required this.angle,
    required this.lines,
    this.jpegQuality = 92,
  });

  /// The encoded image file.
  final Uint8List bytes;

  /// Clockwise rotation applied on top of the EXIF orientation before ML Kit
  /// read the image (see `PassportImageScanner.scanFile`); 0 for as stored.
  final int angle;

  /// Corner points of the two MRZ lines, as ML Kit reported them.
  final List<List<Point<double>>> lines;

  final int jpegQuality;
}

/// Decodes [request]'s image upright, as ML Kit read it, and locates the MRZ
/// in it; `null` when the image cannot be decoded or the MRZ's geometry
/// cannot be trusted.
///
/// ML Kit reads a file with its EXIF orientation applied and reports corners
/// against that upright image — on Android certainly, on iOS by way of the
/// `UIImage` orientation. Should a platform report them against the stored
/// pixels instead, the corners are tried a second time rotated by the EXIF
/// orientation, and the reading that yields a horizontal MRZ block wins.
({imglib.Image image, MrzLocation mrz})? _locateInStill(
  StillPageRequest request,
) {
  final imglib.Image? decoded;
  try {
    decoded = imglib.decodeImage(request.bytes);
  } catch (_) {
    return null; // a truncated or corrupt file; the decoders throw on some
  }
  if (decoded == null) return null;
  // The JPEG decoder bakes the orientation itself and drops the tag; other
  // decoders leave both, so the orientation is read from the file and the
  // bake is a no-op where it has already happened.
  final exifDegrees = _exifDegrees(request.bytes);
  final baked = imglib.bakeOrientation(decoded);
  final image = request.angle == 0
      ? baked
      : imglib.copyRotate(baked, angle: request.angle);

  var mrz = locateMrz(request.lines);
  if (mrz == null && request.angle == 0 && exifDegrees != 0) {
    final sideways = exifDegrees == 90 || exifDegrees == 270;
    final storedWidth = sideways ? baked.height : baked.width;
    final storedHeight = sideways ? baked.width : baked.height;
    mrz = locateMrz([
      for (final line in request.lines)
        [
          for (final p in line)
            () {
              final u = uprightPoint(
                p.x,
                p.y,
                storedWidth,
                storedHeight,
                exifDegrees,
              );
              return Point(u.dx, u.dy);
            }(),
        ],
    ]);
  }
  if (mrz == null) return null;
  return (image: image, mrz: mrz);
}

/// Renders the passport page out of a still image as JPEG bytes, or returns
/// `null` when the image cannot be decoded or the page cannot be found.
///
/// A top-level function so it can run under `compute`.
Uint8List? renderStillPage(StillPageRequest request) {
  final still = _locateInStill(request);
  if (still == null) return null;
  return renderPageJpeg(
    still.image,
    still.mrz,
    quality: request.jpegQuality,
    maxWidth: _maxStillPageWidth,
  );
}

/// What one decode of a still image yields: the two MRZ lines cut out for a
/// second recognizer, and the passport page.
class StillAnalysis {
  const StillAnalysis({this.lines, this.page});

  /// The MRZ lines, or `null` when they could not be located or told apart.
  final MrzLineImages? lines;

  /// The page as JPEG bytes, as [renderStillPage] gives it, or `null`.
  final Uint8List? page;
}

/// Cuts the MRZ lines and the passport page out of a still image in one
/// pass, so that the image — the slow part, for a camera photo — is decoded
/// once.
///
/// A top-level function so it can run under `compute`.
StillAnalysis analyzeStill(StillPageRequest request) {
  final still = _locateInStill(request);
  if (still == null) return const StillAnalysis();
  final preparation = LinePreparation.fromImage(still.image, still.mrz);
  return StillAnalysis(
    lines: preparation == null ? null : prepareLines(preparation),
    page: renderPageJpeg(
      still.image,
      still.mrz,
      quality: request.jpegQuality,
      maxWidth: _maxStillPageWidth,
    ),
  );
}

/// The clockwise rotation the EXIF orientation of the JPEG in [bytes] asks
/// for, or 0 for none, for the mirrored orientations and for other formats.
int _exifDegrees(Uint8List bytes) {
  final imglib.ExifData? exif;
  try {
    exif = imglib.decodeJpgExif(bytes);
  } catch (_) {
    return 0;
  }
  return switch (exif?.imageIfd.orientation) {
    3 => 180,
    6 => 90,
    8 => 270,
    _ => 0,
  };
}

/// Locates the MRZ in the upright frame from the ML Kit [lines] read off
/// [frame], or returns `null` when their geometry cannot be trusted.
///
/// ML Kit reports line corners against the image it was handed, which is
/// the crop, not the frame; but which way up depends on the platform. The
/// Android plugin applies the rotation it is given, so corners come back in
/// the upright crop. The iOS plugin builds its image from the bytes without
/// an orientation, so corners come back in the raw, unrotated crop — which
/// for an iOS frame is the upright crop anyway, since those buffers arrive
/// upright (see `ScanAreaCrop.uprightDegrees`). Rather than trust that split
/// forever, both readings are tried, the platform's expected one first, and
/// the first that yields a horizontal MRZ block wins.
MrzLocation? locateMrzInFrame(List<TextLine> lines, CroppedFrame frame) {
  if (lines.length != 2) return null;
  final rawFirst = frame.format == InputAnalysisImageFormat.bgra8888;
  for (final raw in [rawFirst, !rawFirst]) {
    final located = locateMrz(mrzCornersInFrame(lines, frame, rawSpace: raw));
    if (located != null) return located;
  }
  return null;
}

/// [lines]' corner points in the upright frame's coordinates.
///
/// [rawSpace] says whether the corners are relative to the unrotated crop
/// buffer (and must be rotated by the crop's upright rotation) or already to
/// the upright crop.
List<List<Point<double>>> mrzCornersInFrame(
  List<TextLine> lines,
  CroppedFrame frame, {
  required bool rawSpace,
}) {
  final origin = frame.uprightRectInFrame;
  return [
    for (final line in lines)
      [
        for (final c in line.cornerPoints)
          () {
            var x = c.x.toDouble();
            var y = c.y.toDouble();
            if (rawSpace) {
              final p = uprightPoint(
                x,
                y,
                frame.width,
                frame.height,
                frame.uprightDegrees,
              );
              x = p.dx;
              y = p.dy;
            }
            return Point(x + origin.left, y + origin.top);
          }(),
      ],
  ];
}
