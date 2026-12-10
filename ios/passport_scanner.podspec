Pod::Spec.new do |s|
  s.name             = 'passport_scanner'
  s.version          = '1.1.1'
  s.summary          = 'Scans the machine-readable zone of passports.'
  s.description      = <<-DESC
Reads single lines of MRZ text with Tesseract for the passport_scanner Flutter package.
                       DESC
  s.homepage         = 'https://github.com/alihusseinalissa/passport_scanner'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Ali Hussein Al-Issa' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files = 'passport_scanner/Sources/passport_scanner/**/*.{h,m}'
  s.public_header_files = 'passport_scanner/Sources/passport_scanner/include/**/*.h'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'

  # Tesseract and Leptonica as one static library; built by
  # tool/build_ios_tesseract.sh.
  s.vendored_frameworks = 'passport_scanner/Frameworks/Tesseract.xcframework'
  s.libraries = 'c++'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
end
