#!/bin/bash
# Builds ios/passport_scanner/Frameworks/Tesseract.xcframework: Tesseract and
# Leptonica as one static library, for iOS devices (arm64) and the simulator
# (arm64 and x86_64), from the official source releases.
#
# The framework is committed, so this only needs running to move to another
# Tesseract version. Needs Xcode and CMake (3.22 or newer) with Ninja; the
# CMake that the Android SDK installs is found automatically.
#
# Only what reading a line of text from pixels in memory needs is built: no
# image file formats, no network or archive support, no legacy engine, no
# training tools.
set -euo pipefail

TESSERACT_VERSION=5.5.5
TESSERACT_SHA256=b02cf6f37cfc95be5bf7e4b2d39e51997b1ac41f7beb4e2bd16777bb67561c79
LEPTONICA_VERSION=1.87.0
LEPTONICA_SHA256=c73363397f96eb1295602bf44d708a994ad42046c791bf03ea0505d829bdb6a7
IOS_MIN=13.0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/build/ios_tesseract"
OUT="$ROOT/ios/passport_scanner/Frameworks/Tesseract.xcframework"

CMAKE="$(command -v cmake || true)"
if [ -z "$CMAKE" ]; then
  CMAKE="$(ls -d "${ANDROID_HOME:-$HOME/Library/Android/sdk}"/cmake/*/bin/cmake 2>/dev/null | sort -V | tail -1 || true)"
fi
[ -x "$CMAKE" ] || { echo "CMake not found" >&2; exit 1; }
NINJA="$(command -v ninja || echo "$(dirname "$CMAKE")/ninja")"
[ -x "$NINJA" ] || { echo "Ninja not found" >&2; exit 1; }

mkdir -p "$WORK/src"
cd "$WORK"

# fetch <url> <file> <sha256> <directory>
fetch() {
  if [ ! -f "src/$2" ]; then
    curl --fail --location --silent --show-error -o "src/$2.part" "$1"
    mv "src/$2.part" "src/$2"
  fi
  local sum
  sum="$(shasum -a 256 "src/$2" | cut -d' ' -f1)"
  if [ "$sum" != "$3" ]; then
    echo "Checksum of $2 is $sum, expected $3" >&2
    exit 1
  fi
  rm -rf "src/$4"
  mkdir -p "src/$4"
  tar -xzf "src/$2" -C "src/$4" --strip-components 1
}

fetch "https://github.com/DanBloomberg/leptonica/releases/download/$LEPTONICA_VERSION/leptonica-$LEPTONICA_VERSION.tar.gz" \
  "leptonica-$LEPTONICA_VERSION.tar.gz" "$LEPTONICA_SHA256" leptonica
fetch "https://github.com/tesseract-ocr/tesseract/archive/refs/tags/$TESSERACT_VERSION.tar.gz" \
  "tesseract-$TESSERACT_VERSION.tar.gz" "$TESSERACT_SHA256" tesseract

# build <name> <sdk> <arch>
build() {
  local name=$1 sdk=$2 arch=$3
  local dir="$WORK/$name" prefix="$WORK/$name/prefix"
  rm -rf "$dir"
  mkdir -p "$dir"
  local common=(
    -G Ninja "-DCMAKE_MAKE_PROGRAM=$NINJA"
    -DCMAKE_SYSTEM_NAME=iOS
    "-DCMAKE_OSX_SYSROOT=$sdk"
    "-DCMAKE_OSX_ARCHITECTURES=$arch"
    # Tesseract picks its vector code (NEON, SSE, AVX) by this name.
    "-DCMAKE_SYSTEM_PROCESSOR=$arch"
    "-DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MIN"
    -DCMAKE_BUILD_TYPE=Release
    -DBUILD_SHARED_LIBS=OFF
    "-DCMAKE_INSTALL_PREFIX=$prefix"
    "-DCMAKE_FIND_ROOT_PATH=$prefix"
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO
  )

  "$CMAKE" -S src/leptonica -B "$dir/leptonica" "${common[@]}" \
    -DBUILD_PROG=OFF -DSW_BUILD=OFF \
    -DENABLE_ZLIB=OFF -DENABLE_PNG=OFF -DENABLE_GIF=OFF -DENABLE_JPEG=OFF \
    -DENABLE_TIFF=OFF -DENABLE_WEBP=OFF -DENABLE_OPENJPEG=OFF
  "$CMAKE" --build "$dir/leptonica" --target install

  "$CMAKE" -S src/tesseract -B "$dir/tesseract" "${common[@]}" \
    "-DLeptonica_DIR=$prefix/lib/cmake/leptonica" \
    -DBUILD_TRAINING_TOOLS=OFF -DBUILD_TESTS=OFF -DSW_BUILD=OFF \
    -DLEPT_TIFF_RESULT=1 \
    -DDISABLE_CURL=ON -DDISABLE_ARCHIVE=ON -DDISABLE_TIFF=ON \
    -DOPENMP_BUILD=OFF -DGRAPHICS_DISABLED=ON -DDISABLED_LEGACY_ENGINE=ON \
    -DENABLE_LTO=OFF -DINSTALL_CONFIGS=OFF
  # LEPT_TIFF_RESULT answers a check that would have to run a program on the
  # target: Leptonica is built without TIFF here.
  # Only the library: the command-line program cannot be built for iOS.
  "$CMAKE" --build "$dir/tesseract" --target libtesseract

  local lept tess
  lept="$(find "$prefix/lib" -name 'libleptonica*.a' | head -1)"
  tess="$(find "$dir/tesseract" -name 'libtesseract*.a' | head -1)"
  libtool -static -o "$dir/libTesseract.a" "$tess" "$lept"
}

build device iphoneos arm64
build sim-arm64 iphonesimulator arm64
build sim-x86_64 iphonesimulator x86_64

mkdir -p "$WORK/sim"
lipo -create "$WORK/sim-arm64/libTesseract.a" "$WORK/sim-x86_64/libTesseract.a" \
  -output "$WORK/sim/libTesseract.a"

# Tesseract's C API header and what it includes; nothing of Leptonica's is
# needed to pass pixels in memory.
HEADERS="$WORK/headers"
rm -rf "$HEADERS"
mkdir -p "$HEADERS/tesseract"
cp src/tesseract/include/tesseract/capi.h src/tesseract/include/tesseract/export.h \
  "$HEADERS/tesseract/"

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework \
  -library "$WORK/device/libTesseract.a" -headers "$HEADERS" \
  -library "$WORK/sim/libTesseract.a" -headers "$HEADERS" \
  -output "$OUT"

cp src/tesseract/LICENSE "$(dirname "$OUT")/LICENSE-tesseract"
cp src/leptonica/leptonica-license.txt "$(dirname "$OUT")/LICENSE-leptonica"
du -sh "$OUT"
