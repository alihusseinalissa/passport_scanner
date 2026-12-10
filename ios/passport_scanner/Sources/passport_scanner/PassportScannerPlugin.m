#import "./include/passport_scanner/PassportScannerPlugin.h"

#import <tesseract/capi.h>

/// One engine is kept between calls and used from one serial queue only:
/// Tesseract is not thread-safe, and loading the model takes far longer than
/// a read.
@implementation PassportScannerPlugin {
  dispatch_queue_t _queue;
  // Touched on _queue only.
  TessBaseAPI *_engine;
  NSString *_loaded;
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  FlutterMethodChannel *channel =
      [FlutterMethodChannel methodChannelWithName:@"passport_scanner/tesseract"
                                  binaryMessenger:[registrar messenger]];
  PassportScannerPlugin *instance = [[PassportScannerPlugin alloc] init];
  [registrar addMethodCallDelegate:instance channel:channel];
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _queue = dispatch_queue_create("passport_scanner.tesseract", DISPATCH_QUEUE_SERIAL);
  }
  return self;
}

- (void)dealloc {
  [self releaseEngine];
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if (![@[ @"init", @"readLines", @"dispose" ] containsObject:call.method]) {
    result(FlutterMethodNotImplemented);
    return;
  }
  dispatch_async(_queue, ^{
    NSString *error = nil;
    id value = nil;
    if ([call.method isEqualToString:@"init"]) {
      error = [self loadLanguage:call.arguments[@"language"] from:call.arguments[@"dataPath"]];
      // A literal: `@(error == nil)` would box a C int, which Dart receives as
      // an integer, not a boolean. A failure travels as a FlutterError instead.
      value = @YES;
    } else if ([call.method isEqualToString:@"readLines"]) {
      value = [self readLines:call.arguments[@"lines"] error:&error];
    } else {
      [self releaseEngine];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      result(error == nil ? value
                          : [FlutterError errorWithCode:@"tesseract" message:error details:nil]);
    });
  });
}

/// Loads the model `language` from the `tessdata` folder inside `dataPath`.
/// A second call for the same model is a no-op. Returns an error message, or
/// nil on success.
- (NSString *)loadLanguage:(NSString *)language from:(NSString *)dataPath {
  if (![language isKindOfClass:[NSString class]] || ![dataPath isKindOfClass:[NSString class]]) {
    return @"bad arguments";
  }
  NSString *key = [NSString stringWithFormat:@"%@|%@", dataPath, language];
  if (_engine != NULL && [key isEqualToString:_loaded]) return nil;
  [self releaseEngine];

  NSString *tessdata = [dataPath stringByAppendingPathComponent:@"tessdata"];
  TessBaseAPI *api = TessBaseAPICreate();
  if (TessBaseAPIInit2(api, tessdata.fileSystemRepresentation, language.UTF8String,
                       OEM_LSTM_ONLY) != 0) {
    TessBaseAPIDelete(api);
    return [NSString stringWithFormat:@"could not load %@ from %@", language, tessdata];
  }
  TessBaseAPISetPageSegMode(api, PSM_SINGLE_LINE);
  _engine = api;
  _loaded = key;
  return nil;
}

/// Reads each 8-bit grayscale image in `lines` as one line of text.
- (NSArray<NSString *> *)readLines:(NSArray *)lines error:(NSString **)error {
  if (_engine == NULL) {
    *error = @"not initialised";
    return nil;
  }
  NSMutableArray<NSString *> *out = [NSMutableArray array];
  for (NSDictionary *line in lines) {
    FlutterStandardTypedData *bytes = line[@"bytes"];
    int width = [line[@"width"] intValue];
    int height = [line[@"height"] intValue];
    if (![bytes isKindOfClass:[FlutterStandardTypedData class]] || width <= 0 || height <= 0 ||
        bytes.data.length < (NSUInteger)width * (NSUInteger)height) {
      *error = @"bad line image";
      return nil;
    }
    TessBaseAPISetImage(_engine, bytes.data.bytes, width, height, 1, width);
    char *text = TessBaseAPIGetUTF8Text(_engine);
    NSString *string = text == NULL ? nil : [NSString stringWithUTF8String:text];
    if (text != NULL) TessDeleteText(text);
    [out addObject:[(string ?: @"") stringByTrimmingCharactersInSet:
                                        [NSCharacterSet whitespaceAndNewlineCharacterSet]]];
  }
  TessBaseAPIClear(_engine);
  return out;
}

- (void)releaseEngine {
  if (_engine != NULL) {
    TessBaseAPIEnd(_engine);
    TessBaseAPIDelete(_engine);
    _engine = NULL;
    _loaded = nil;
  }
}

@end
