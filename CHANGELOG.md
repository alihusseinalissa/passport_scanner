## 1.2.0

* The MRZ is now read by Tesseract with a model trained on OCR-B, the font the
  MRZ is printed in. ML Kit still finds the two lines; they are then cut out of
  the frame or photo, straightened, evened out in lighting and read by
  Tesseract. This addresses ML Kit reading the filler `<` as `K`, which
  produced names such as `MARIAK` that pass every check digit. Tesseract's
  reading is used whenever it validates; ML Kit's is the fallback, at once for
  a still image and after four rejected frames in a row on the camera.
* New `useTesseract` parameter (default `true`) on `PassportScannerWidget`,
  `PassportImageScanner`, `scanPassportImage` and `scanPassportFromGallery`;
  `false` restores ML Kit alone.
* New diagnostics for comparing the two recognizers:
  `PassportScannerWidget.onReadDiagnostics` and `PassportScan.diagnostics`,
  both carrying a `MrzReadDiagnostics`.
* A read with one extra character at an end of a line — typically the page
  edge — is now repaired when the check digits confirm the repair.
* A reading is now rejected when its issuing State or nationality is not a
  code from ICAO Doc 9303 (ISO 3166-1 plus ICAO's own, such as `D`, `RKS` and
  `XXA`), or when its sex is not `M`, `F` or unspecified. No check digit covers
  these fields, so a misread such as `IRA` for `IRQ` used to be returned as a
  valid scan. This applies to both recognizers.
* Android camera frames are analysed at 1280 pixels wide instead of 640, which
  roughly doubles the size of each MRZ character.
* Fixed Flutter's "competing ParentDataWidget" assertion, which the scan-area
  outline tripped in debug builds.
* **Requirements:** the package now contains native code. Flutter 3.41 or
  newer is required. On Android, Tesseract4Android is fetched from JitPack (see
  the README if your Gradle settings forbid project repositories). On iOS,
  Tesseract ships inside the package; nothing to set up.

## 1.1.1

* Fixed the captured image on iOS, which came out a quarter turn round and
  cropped to the wrong part of the scene. The scanner rotated iOS analysis
  frames by 90°, but camerawesome pins the capture connection to portrait, so
  those buffers arrive upright already — and what iOS reports alongside them is
  the device orientation, not a rotation the buffer needs. The scan area was
  also placed in a 4:3 field of view, which only Android needs: on iOS one
  capture output feeds both the preview and the analysis stream, so the preview
  shows the frame itself. Together the two mistakes cropped roughly the whole
  frame instead of the outlined rectangle, so the JPEG kept the surroundings the
  outline was there to exclude. The MRZ read correctly throughout — the crop
  stayed centred either way — so only the saved image was affected.

## 1.1.0

* The image handed to `onScanned` is now the passport page alone. Once the
  MRZ is confirmed, the page's edges are located in the frame around it —
  predicted from the ICAO 9303 page layout, then snapped to the edges actually
  visible — and the page is warped upright to the ID-3 aspect ratio (125 × 88).
  The JPEG no longer contains the desk, hands or the facing page that the
  scan-area rectangle let in, and a passport held at a slight angle comes out
  square. Detection runs on the whole frame, so a page that overhangs the
  outline is still captured whole. If the edges cannot be found (for example a
  page on a background of the same brightness), the scan area is cropped as
  before.
* Still-image scans get the same treatment: on success, `PassportScan.imagePath`
  now points to a JPEG of the passport page cut out of the photo, and the new
  `sourcePath` keeps the photo as given. When the page cannot be found,
  `imagePath` is the source photo, as before.
* The JPEG is now rendered on a worker isolate, so the UI no longer stalls
  while the capture is encoded.

## 1.0.0

* Added still-image scanning: `scanPassportFromGallery()` opens the system photo
  picker, `scanPassportImage(path)` reads an image already on disk, and
  `PassportImageScanner` scans several images with one ML Kit recognizer. Both
  return a `PassportScan` carrying either a check-digit validated `MRZResult` or
  a `PassportScanFailure`. An image that yields nothing as stored is retried at
  90°, 270° and 180°, so sideways and upside-down photos still scan.
* **Breaking:** `precision: N` now means exactly N identical reads (it previously
  required N + 1, and `precision: 1` could never succeed). The default drops from
  3 to 2 — every read is now check-digit validated, so two identical reads is a
  strong signal and scans complete faster. `precision` must be at least 1.
* MRZ lines are selected by shape across all recognized text instead of assuming
  the last ML Kit block is the MRZ.
* Filler runs that ML Kit collapses (`<<<<<<<<<<<<<<<<` read as `<<<<<<<`) are
  restored before parsing, and MRZ lines shortened that way are no longer
  discarded. When the collapse also swallowed the trailing check digits of an
  empty personal number, the composite check digit is computed rather than
  read; every other field is still verified against its own check digit.
* Look-alike characters (`O/0`, `I/1`, `S/5`, `B/8`, `Z/2`, `G/6`) are corrected
  by field position, and the document number is arbitrated with its check digit,
  so near-miss frames are recovered instead of discarded.
* `onNoMrzFound` and `onParsingFailed` are throttled to at most once every 2
  seconds; `onParsingFailed` fires only after arbitration also fails.
* The scan-area overlay is now real: text recognition runs only on the frame
  region inside the passport-shaped outline, and the outline is drawn where the
  crop is taken, so what you aim at is what gets scanned. The outline has the
  ID-3 passport aspect ratio and is centred on the preview.
* **Breaking:** the image handed to `onScanned` is now a crop of the scan area
  (the passport page as framed), rotated upright, instead of the full camera
  frame rotated by a fixed 90°. It honours the frame's real rotation on both
  platforms and the row stride of iOS buffers, so it is no longer sideways in
  landscape or sheared on devices that pad rows.
* **Breaking:** `BarcodeFocusAreaPainter` is replaced by `ScanAreaPainter`, and
  the internal `ml_kit_utils` library is no longer published.

## 0.3.3

* Fixed image rotation for iOS

## 0.3.2

* Bug fix

## 0.3.1

* Added onNoMrzFound

## 0.3.0

* Save the scanned image file in the cache, and return the path of the saved image
* Added a button to toggle flash

## 0.2.0 (RETRACTED)

* Enhance the UI.
* Return the path of the scanned image.

## 0.1.0

* First stable release.
* Added precision (the max number of duplicated scans before assuming that the result is correct).
* Added onParsingFailed listener.

## 0.0.3

* Updated README.md instructions for iOS and Android setup.
* Added an example app.

## 0.0.2

* Correction for pubspec.yaml.

## 0.0.1

* Initial release.
