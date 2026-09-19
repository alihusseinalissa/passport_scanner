import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:camerawesome/camerawesome_plugin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as imglib;
import 'package:passport_scanner/src/frame_crop.dart';
import 'package:passport_scanner/src/passport_capture.dart';
import 'package:passport_scanner/src/passport_edges.dart';
import 'package:passport_scanner/src/scan_geometry.dart';

import 'passport_edges_test.dart' show Scene, rotatedPage;

TextLine lineAt(List<Point<double>> corners) => TextLine(
  text: 'P<UTOTEST<<LINE<<<<<<<<<<<<<<<<<<<<<<<<<<<<<',
  elements: const [],
  boundingBox: Rect.fromLTRB(
    corners.map((c) => c.x).reduce(min),
    corners.map((c) => c.y).reduce(min),
    corners.map((c) => c.x).reduce(max),
    corners.map((c) => c.y).reduce(max),
  ),
  recognizedLanguages: const [],
  cornerPoints: [for (final c in corners) Point(c.x.round(), c.y.round())],
  confidence: null,
  angle: null,
);

/// Packed NV21 (grey, so chroma is neutral) of an RGB image.
Uint8List toNv21(imglib.Image img) {
  final w = img.width, h = img.height;
  final out = Uint8List(w * h * 3 ~/ 2)..fillRange(w * h, w * h * 3 ~/ 2, 128);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = img.getPixel(x, y);
      final l = (p.r * 299 + p.g * 587 + p.b * 114) / 1000;
      out[y * w + x] = (16 + l * 219 / 255).round();
    }
  }
  return out;
}

/// Row padding used for the synthetic iOS buffers, as CoreVideo aligns rows.
const bgraPad = 32;

/// Packed BGRA of an RGB image, with [pad] bytes of padding after each row.
Uint8List toBgra(imglib.Image img, {int pad = 0}) {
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

/// Mean red channel over the outermost one-pixel ring of the image.
double borderMean(imglib.Image img) {
  var sum = 0.0;
  var n = 0;
  for (var x = 0; x < img.width; x++) {
    sum += img.getPixel(x, 0).r + img.getPixel(x, img.height - 1).r;
    n += 2;
  }
  for (var y = 1; y < img.height - 1; y++) {
    sum += img.getPixel(0, y).r + img.getPixel(img.width - 1, y).r;
    n += 2;
  }
  return sum / n;
}

/// Darkest red value on the outermost ring of the image.
num borderMin(imglib.Image img) {
  num lowest = 255;
  for (var x = 0; x < img.width; x++) {
    lowest = min(
      lowest,
      min(img.getPixel(x, 0).r, img.getPixel(x, img.height - 1).r),
    );
  }
  for (var y = 0; y < img.height; y++) {
    lowest = min(
      lowest,
      min(img.getPixel(0, y).r, img.getPixel(img.width - 1, y).r),
    );
  }
  return lowest;
}

void main() {
  // A 480×640 upright scene (portrait phone), delivered by the camera as a
  // 640×480 landscape NV21 buffer that needs 90° clockwise to come upright.
  final scene = Scene(rotatedPage(240, 330, 400, 4));
  final upright = scene.render();
  final rawImage = imglib.copyRotate(upright, angle: -90);
  final nv21 = toNv21(rawImage);
  final scanRaw = scanAreaInFrame(
    visible: const Rectangle(0, 0, 640, 480),
    uprightDegrees: 90,
    bounds: const Rectangle(0, 0, 640, 480),
  );
  final crop = CroppedFrame(
    bytes: cropNv21(nv21, 640, 480, scanRaw),
    width: scanRaw.width,
    height: scanRaw.height,
    format: InputAnalysisImageFormat.nv21,
    uprightDegrees: 90,
    sourceRect: scanRaw,
    frameWidth: 640,
    frameHeight: 480,
  );
  final cropUpright = crop.uprightRectInFrame;
  final mrzInFrame = scene.mrzLines();

  /// The MRZ corners as the Android plugin reports them: relative to the
  /// upright crop.
  final androidLines = [
    for (final line in mrzInFrame)
      lineAt([
        for (final p in line)
          Point(p.x - cropUpright.left, p.y - cropUpright.top),
      ]),
  ];

  /// The same corners as the iOS plugin reports them: relative to the raw,
  /// unrotated crop buffer. Inverse of a 90° clockwise rotation of a
  /// width × height crop: upright (x, y) came from raw (y, height − x).
  final iosLines = [
    for (final line in mrzInFrame)
      lineAt([
        for (final p in line)
          Point(p.y - cropUpright.top, crop.height - (p.x - cropUpright.left)),
      ]),
  ];

  group('mrzCornersInFrame', () {
    test('offsets upright-crop corners into the frame', () {
      final pts = mrzCornersInFrame(androidLines, crop, rawSpace: false);
      for (var l = 0; l < 2; l++) {
        for (var i = 0; i < 4; i++) {
          expect(pts[l][i].distanceTo(mrzInFrame[l][i]), lessThan(1));
        }
      }
    });

    test('rotates raw-crop corners before offsetting them', () {
      final pts = mrzCornersInFrame(iosLines, crop, rawSpace: true);
      for (var l = 0; l < 2; l++) {
        for (var i = 0; i < 4; i++) {
          expect(pts[l][i].distanceTo(mrzInFrame[l][i]), lessThan(1));
        }
      }
    });
  });

  group('locateMrzInFrame', () {
    test('reads Android (upright-space) corners', () {
      final m = locateMrzInFrame(androidLines, crop)!;
      expect(m.origin.distanceTo(mrzInFrame[0][0]), lessThan(1.5));
      expect(m.direction.x, greaterThan(0.99));
    });

    test('reads iOS (raw-space) corners off a BGRA crop', () {
      final bgraCrop = CroppedFrame(
        bytes: Uint8List(crop.width * crop.height * 4),
        width: crop.width,
        height: crop.height,
        format: InputAnalysisImageFormat.bgra8888,
        uprightDegrees: 90,
        sourceRect: scanRaw,
        frameWidth: 640,
        frameHeight: 480,
      );
      final m = locateMrzInFrame(iosLines, bgraCrop)!;
      expect(m.origin.distanceTo(mrzInFrame[0][0]), lessThan(1.5));
    });

    test('falls back to the other convention when the first is sideways', () {
      // Raw-space corners on an NV21 crop: the upright reading is vertical
      // and rejected, the raw reading is horizontal and accepted.
      final m = locateMrzInFrame(iosLines, crop)!;
      expect(m.origin.distanceTo(mrzInFrame[0][0]), lessThan(1.5));
    });

    test('gives up without exactly two lines', () {
      expect(locateMrzInFrame([androidLines.first], crop), isNull);
    });
  });

  group('renderCapture', () {
    final frame = RawFrame(
      bytes: nv21,
      width: 640,
      height: 480,
      format: InputAnalysisImageFormat.nv21,
      bytesPerRow: 640,
      uprightDegrees: 90,
    );

    test('returns the page alone, upright, at the ID-3 aspect ratio', () {
      final jpeg = renderCapture(
        PageCaptureRequest(
          frame: frame,
          scanArea: cropUpright,
          mrz: locateMrzInFrame(androidLines, crop),
        ),
      );
      final out = imglib.decodeJpg(jpeg)!;
      expect(out.width / out.height, closeTo(passportAspectRatio, 0.02));
      expect(out.width, closeTo(400, 6));
      // No table in the picture: even the outermost ring is paper (JPEG
      // ringing aside).
      expect(borderMean(out), greaterThan(200));
      expect(borderMin(out), greaterThan(150));
      // The MRZ ink is near the bottom, where the layout puts it.
      final mrzRow = ((88 - 5.5 - 1.25) / 88 * out.height).round();
      expect(out.getPixel(out.width ~/ 2, mrzRow).r, lessThan(90));
    });

    test('falls back to the scan area without an MRZ location', () {
      final jpeg = renderCapture(
        PageCaptureRequest(frame: frame, scanArea: cropUpright, mrz: null),
      );
      final out = imglib.decodeJpg(jpeg)!;
      expect(out.width, cropUpright.width);
      expect(out.height, cropUpright.height);
      // The scan area is wider than the page, so it shows table too.
      expect(borderMean(out), lessThan(120));
    });

    test('falls back when the located page is not in the frame', () {
      const farAway = MrzLocation(
        origin: Point(2000, 2000),
        direction: Point(1, 0),
        width: 300,
        height: 25,
        linePitch: 17,
      );
      final jpeg = renderCapture(
        PageCaptureRequest(frame: frame, scanArea: cropUpright, mrz: farAway),
      );
      final out = imglib.decodeJpg(jpeg)!;
      expect(out.width, cropUpright.width);
    });
  });

  // iOS pins the capture connection to portrait, so the BGRA buffer arrives
  // upright and is also what the preview shows. Rotating it, as the scanner
  // once did on the strength of the device orientation iOS reports, left the
  // capture a quarter turn out and cropped to the wrong part of the scene,
  // even though the MRZ still read (the crop stays centred either way).
  group('the iOS frame, end to end', () {
    final img = Bgra8888Image(
      width: upright.width,
      height: upright.height,
      planes: [
        ImagePlane(
          bytes: toBgra(upright, pad: bgraPad),
          bytesPerRow: upright.width * 4 + bgraPad,
          bytesPerPixel: 4,
          height: upright.height,
          width: upright.width,
        ),
      ],
      format: InputAnalysisImageFormat.bgra8888,
      // Whatever way the device is held, the buffer is portrait.
      rotation: InputAnalysisImageRotation.rotation90deg,
    );

    test('is cropped to the scan area the overlay draws', () {
      final frame = img.cropToScanArea()!;
      final overlay = scanAreaFor(
        Size(upright.width.toDouble(), upright.height.toDouble()),
      );
      expect(frame.uprightDegrees, 0);
      expect(frame.width, closeTo(overlay.width, 2));
      expect(frame.height, closeTo(overlay.height, 2));
      expect(frame.sourceRect.left, closeTo(overlay.left, 2));
      expect(frame.sourceRect.top, closeTo(overlay.top, 2));
    });

    test('yields the page alone, upright', () {
      final frame = img.cropToScanArea()!;
      final origin = frame.uprightRectInFrame;
      // ML Kit on iOS builds its image from the bytes without an
      // orientation, so it reports corners against the crop as handed over.
      final lines = [
        for (final line in scene.mrzLines())
          lineAt([
            for (final p in line) Point(p.x - origin.left, p.y - origin.top),
          ]),
      ];
      final jpeg = renderCapture(
        PageCaptureRequest(
          frame: img.snapshot()!,
          scanArea: origin,
          mrz: locateMrzInFrame(lines, frame),
        ),
      );
      final out = imglib.decodeJpg(jpeg)!;
      expect(out.width / out.height, closeTo(passportAspectRatio, 0.02));
      expect(out.width, closeTo(400, 6));
      // The page alone: no table anywhere on the outermost ring.
      expect(borderMean(out), greaterThan(200));
      expect(borderMin(out), greaterThan(150));
      // Upright, so the MRZ ink lies along a row near the bottom.
      final mrzRow = ((88 - 5.5 - 1.25) / 88 * out.height).round();
      expect(out.getPixel(out.width ~/ 2, mrzRow).r, lessThan(90));
      expect(out.getPixel(out.width ~/ 4, mrzRow).r, lessThan(90));
    });
  });

  group('renderStillPage', () {
    // Stored on its side with EXIF orientation 6 (rotate 90° CW to display).
    final upright = scene.render();
    final stored = imglib.copyRotate(upright, angle: -90)
      ..exif.imageIfd.orientation = 6;
    final bytes = imglib.encodeJpg(stored, quality: 95);

    test('finds the page from corners in the displayed image', () {
      final jpeg = renderStillPage(
        StillPageRequest(bytes: bytes, angle: 0, lines: scene.mrzLines()),
      )!;
      final out = imglib.decodeJpg(jpeg)!;
      expect(out.width / out.height, closeTo(passportAspectRatio, 0.02));
      expect(borderMean(out), greaterThan(200));
    });

    test('falls back to corners in the stored pixels', () {
      // Inverse of the 90° CW display rotation of a 640×480 buffer:
      // displayed (x, y) came from stored (y, 480 − x).
      final storedLines = [
        for (final line in scene.mrzLines())
          [for (final p in line) Point(p.y, 480 - p.x)],
      ];
      final jpeg = renderStillPage(
        StillPageRequest(bytes: bytes, angle: 0, lines: storedLines),
      )!;
      final out = imglib.decodeJpg(jpeg)!;
      expect(out.width / out.height, closeTo(passportAspectRatio, 0.02));
      expect(borderMean(out), greaterThan(200));
    });

    test('handles a rotated retry, whose corners are in the rotated image', () {
      // Stored upside down without EXIF; the 180° retry is what read it.
      final flipped = imglib.copyRotate(upright, angle: 180);
      final jpeg = renderStillPage(
        StillPageRequest(
          bytes: imglib.encodeJpg(flipped, quality: 95),
          angle: 180,
          lines: scene.mrzLines(),
        ),
      )!;
      final out = imglib.decodeJpg(jpeg)!;
      expect(borderMean(out), greaterThan(200));
    });

    test('returns null for undecodable bytes or a sideways MRZ', () {
      expect(
        renderStillPage(
          StillPageRequest(
            bytes: Uint8List.fromList([1, 2, 3]),
            angle: 0,
            lines: scene.mrzLines(),
          ),
        ),
        isNull,
      );
      expect(
        renderStillPage(
          StillPageRequest(bytes: bytes, angle: 0, lines: const [[], []]),
        ),
        isNull,
      );
    });
  });
}
