import 'dart:math' show Rectangle;
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:camerawesome/camerawesome_plugin.dart';
import 'package:google_mlkit_commons/google_mlkit_commons.dart';
import 'package:image/image.dart' as imglib;

import 'scan_geometry.dart';

/// A packed, unrotated cut-out of an analysis frame.
///
/// [bytes] hold [width] × [height] pixels in [format] with no row padding:
/// NV21 is the Y plane followed by the interleaved VU plane; BGRA8888 is four
/// bytes per pixel. [uprightDegrees] is the clockwise rotation that makes
/// the pixels upright. [sourceRect] is where the cut-out sits in the raw
/// [frameWidth] × [frameHeight] frame it was taken from.
class CroppedFrame {
  const CroppedFrame({
    required this.bytes,
    required this.width,
    required this.height,
    required this.format,
    required this.uprightDegrees,
    required this.sourceRect,
    required this.frameWidth,
    required this.frameHeight,
  }) : assert(
         format == InputAnalysisImageFormat.nv21 ||
             format == InputAnalysisImageFormat.bgra8888,
       );

  final Uint8List bytes;
  final int width;
  final int height;
  final InputAnalysisImageFormat format;
  final int uprightDegrees;
  final Rectangle<int> sourceRect;
  final int frameWidth;
  final int frameHeight;

  /// Where this cut-out sits in the upright frame.
  Rectangle<int> get uprightRectInFrame =>
      uprightRect(sourceRect, frameWidth, frameHeight, uprightDegrees);

  bool get _isBgra => format == InputAnalysisImageFormat.bgra8888;

  /// Bytes per row of the packed buffer.
  int get bytesPerRow => _isBgra ? width * 4 : width;

  /// Wraps the buffer for ML Kit, which rotates it by [uprightDegrees]
  /// itself.
  InputImage toInputImage() => InputImage.fromBytes(
    bytes: bytes,
    metadata: InputImageMetadata(
      size: Size(width.toDouble(), height.toDouble()),
      rotation: _inputImageRotation(uprightDegrees),
      format: _isBgra ? InputImageFormat.bgra8888 : InputImageFormat.nv21,
      bytesPerRow: bytesPerRow,
    ),
  );

  /// Decodes the buffer to RGB and rotates it upright.
  imglib.Image toImage() {
    final decoded = _isBgra
        ? bgra8888ToImage(bytes, width, height)
        : nv21ToImage(bytes, width, height);
    return uprightDegrees == 0
        ? decoded
        : imglib.copyRotate(decoded, angle: uprightDegrees);
  }
}

InputImageRotation _inputImageRotation(int degrees) => switch (degrees) {
  0 => InputImageRotation.rotation0deg,
  90 => InputImageRotation.rotation90deg,
  180 => InputImageRotation.rotation180deg,
  270 => InputImageRotation.rotation270deg,
  _ => throw ArgumentError.value(degrees, 'degrees'),
};

/// Cuts [rect] out of a packed NV21 buffer of [srcWidth] × [srcHeight].
///
/// [rect] must have even position and size (chroma is subsampled 2×2).
Uint8List cropNv21(
  Uint8List src,
  int srcWidth,
  int srcHeight,
  Rectangle<int> rect,
) {
  assert(rect.left.isEven && rect.top.isEven, 'NV21 crop origin must be even');
  assert(
    rect.width.isEven && rect.height.isEven,
    'NV21 crop size must be even',
  );
  assert(
    rect.right <= srcWidth && rect.bottom <= srcHeight,
    'crop outside frame',
  );
  assert(src.length >= srcWidth * srcHeight * 3 ~/ 2, 'NV21 buffer too short');

  final w = rect.width;
  final h = rect.height;
  final out = Uint8List(w * h * 3 ~/ 2);

  for (var y = 0; y < h; y++) {
    final srcStart = (rect.top + y) * srcWidth + rect.left;
    out.setRange(y * w, y * w + w, src, srcStart);
  }

  final srcUv = srcWidth * srcHeight;
  final dstUv = w * h;
  for (var y = 0; y < h ~/ 2; y++) {
    final srcStart = srcUv + (rect.top ~/ 2 + y) * srcWidth + rect.left;
    out.setRange(dstUv + y * w, dstUv + y * w + w, src, srcStart);
  }
  return out;
}

/// Cuts [rect] out of a BGRA8888 buffer whose rows are [srcBytesPerRow]
/// apart (iOS pads rows), returning a packed buffer.
Uint8List cropBgra8888(Uint8List src, int srcBytesPerRow, Rectangle<int> rect) {
  assert(rect.left * 4 + rect.width * 4 <= srcBytesPerRow, 'crop outside row');
  assert(src.length >= rect.bottom * srcBytesPerRow, 'BGRA buffer too short');

  final rowBytes = rect.width * 4;
  final out = Uint8List(rowBytes * rect.height);
  for (var y = 0; y < rect.height; y++) {
    final srcStart = (rect.top + y) * srcBytesPerRow + rect.left * 4;
    out.setRange(y * rowBytes, y * rowBytes + rowBytes, src, srcStart);
  }
  return out;
}

/// Decodes a packed NV21 buffer (BT.601 limited range) to RGB.
imglib.Image nv21ToImage(Uint8List bytes, int width, int height) {
  final image = imglib.Image(width: width, height: height);
  final uvOffset = width * height;
  for (var y = 0; y < height; y++) {
    final yRow = y * width;
    final uvRow = uvOffset + (y >> 1) * width;
    for (var x = 0; x < width; x++) {
      final uvIndex = uvRow + (x & ~1);
      final c = (bytes[yRow + x] - 16).clamp(0, 255);
      final e = bytes[uvIndex] - 128; // V
      final d = bytes[uvIndex + 1] - 128; // U
      final r = ((298 * c + 409 * e + 128) >> 8).clamp(0, 255);
      final g = ((298 * c - 100 * d - 208 * e + 128) >> 8).clamp(0, 255);
      final b = ((298 * c + 516 * d + 128) >> 8).clamp(0, 255);
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return image;
}

/// Decodes a BGRA8888 buffer to RGB. Rows are [bytesPerRow] apart, which
/// defaults to a packed buffer.
imglib.Image bgra8888ToImage(
  Uint8List bytes,
  int width,
  int height, {
  int? bytesPerRow,
}) {
  final stride = bytesPerRow ?? width * 4;
  final image = imglib.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    final row = y * stride;
    for (var x = 0; x < width; x++) {
      final i = row + x * 4;
      image.setPixelRgb(x, y, bytes[i + 2], bytes[i + 1], bytes[i]);
    }
  }
  return image;
}

extension ScanAreaCrop on AnalysisImage {
  /// Whether this frame is the very buffer the preview displays.
  ///
  /// True on iOS: camerawesome hands one `AVCaptureVideoDataOutput` to both
  /// the preview texture and the analysis stream, and BGRA8888 is the only
  /// format that output produces.
  bool get _isPreviewBuffer => format == InputAnalysisImageFormat.bgra8888;

  /// Clockwise rotation, in degrees, that makes this frame upright.
  ///
  /// Android hands out analysis frames in sensor orientation and reports the
  /// rotation that makes them upright, so its value is used as given.
  ///
  /// iOS pins the capture connection to `AVCaptureVideoOrientationPortrait`,
  /// so its buffers arrive upright already, whichever way the device is held
  /// — and since the preview shows that same buffer unrotated, upright is
  /// exactly how the user sees it. What iOS reports in `rotation` is the
  /// device orientation, not a rotation the buffer needs, so it is ignored.
  int get uprightDegrees {
    if (_isPreviewBuffer) return 0;
    return switch (rotation) {
      InputAnalysisImageRotation.rotation0deg => 0,
      InputAnalysisImageRotation.rotation90deg => 90,
      InputAnalysisImageRotation.rotation180deg => 180,
      InputAnalysisImageRotation.rotation270deg => 270,
    };
  }

  /// The part of this frame the preview shows, in raw frame pixels.
  ///
  /// When the frame is the preview buffer, that is all of it. Otherwise the
  /// two streams are separate and the frame is placed in the preview's field
  /// of view by [previewFieldOfView], which may reach outside the frame.
  Rectangle<int> get previewedRect => _isPreviewBuffer
      ? Rectangle<int>(0, 0, width, height)
      : previewFieldOfView(width, height);

  /// Cuts the scan area (see [scanAreaFor]) out of this frame, or returns
  /// `null` for formats the scanner does not handle.
  CroppedFrame? cropToScanArea() {
    final degrees = uprightDegrees;
    final rect = scanAreaInFrame(
      visible: previewedRect,
      uprightDegrees: degrees,
      bounds: Rectangle<int>(0, 0, width, height),
    );
    if (rect.width == 0 || rect.height == 0) return null;
    return when<CroppedFrame?>(
      nv21: (i) => CroppedFrame(
        bytes: cropNv21(i.bytes, width, height, rect),
        width: rect.width,
        height: rect.height,
        format: InputAnalysisImageFormat.nv21,
        uprightDegrees: degrees,
        sourceRect: rect,
        frameWidth: width,
        frameHeight: height,
      ),
      bgra8888: (i) => CroppedFrame(
        bytes: cropBgra8888(i.bytes, i.planes.first.bytesPerRow, rect),
        width: rect.width,
        height: rect.height,
        format: InputAnalysisImageFormat.bgra8888,
        uprightDegrees: degrees,
        sourceRect: rect,
        frameWidth: width,
        frameHeight: height,
      ),
    );
  }

  /// Copies the whole frame out as a [RawFrame] that can be sent to another
  /// isolate, or returns `null` for formats the scanner does not handle.
  RawFrame? snapshot() => when<RawFrame?>(
    nv21: (i) => RawFrame(
      bytes: i.bytes,
      width: width,
      height: height,
      format: InputAnalysisImageFormat.nv21,
      bytesPerRow: width,
      uprightDegrees: uprightDegrees,
    ),
    bgra8888: (i) => RawFrame(
      bytes: i.bytes,
      width: width,
      height: height,
      format: InputAnalysisImageFormat.bgra8888,
      bytesPerRow: i.planes.first.bytesPerRow,
      uprightDegrees: uprightDegrees,
    ),
  );
}

/// A whole analysis frame, as delivered by the camera, with what is needed
/// to decode it upright.
///
/// Unlike [CroppedFrame] the buffer is not repacked: BGRA rows are
/// [bytesPerRow] apart, which on iOS includes padding. Holds only plain
/// data, so it can be handed to `compute`.
class RawFrame {
  const RawFrame({
    required this.bytes,
    required this.width,
    required this.height,
    required this.format,
    required this.bytesPerRow,
    required this.uprightDegrees,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final InputAnalysisImageFormat format;
  final int bytesPerRow;
  final int uprightDegrees;

  /// Decodes the frame to RGB and rotates it upright.
  imglib.Image toUprightImage() {
    final decoded = format == InputAnalysisImageFormat.bgra8888
        ? bgra8888ToImage(bytes, width, height, bytesPerRow: bytesPerRow)
        : nv21ToImage(bytes, width, height);
    return uprightDegrees == 0
        ? decoded
        : imglib.copyRotate(decoded, angle: uprightDegrees);
  }
}
