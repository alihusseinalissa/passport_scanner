package com.alihusseinalissa.passport_scanner;

import android.os.Handler;
import android.os.Looper;

import androidx.annotation.NonNull;

import com.googlecode.tesseract.android.TessBaseAPI;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;

/**
 * Reads single lines of MRZ text with Tesseract.
 *
 * <p>One engine is kept between calls and used from one worker thread only:
 * Tesseract is not thread-safe, and loading the model takes far longer than a
 * read.
 */
public class PassportScannerPlugin implements FlutterPlugin, MethodCallHandler {
  private MethodChannel channel;
  private final ExecutorService worker = Executors.newSingleThreadExecutor();
  private final Handler main = new Handler(Looper.getMainLooper());

  // Touched on the worker thread only.
  private TessBaseAPI engine;
  private String loaded;

  @Override
  public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
    channel = new MethodChannel(binding.getBinaryMessenger(), "passport_scanner/tesseract");
    channel.setMethodCallHandler(this);
  }

  @Override
  public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
    channel.setMethodCallHandler(null);
    worker.execute(this::release);
    worker.shutdown();
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull Result result) {
    switch (call.method) {
      case "init":
        {
          final String dataPath = call.argument("dataPath");
          final String language = call.argument("language");
          run(result, () -> init(dataPath, language));
          break;
        }
      case "readLines":
        {
          final List<Map<String, Object>> lines = call.argument("lines");
          run(result, () -> readLines(lines));
          break;
        }
      case "dispose":
        run(
            result,
            () -> {
              release();
              return null;
            });
        break;
      default:
        result.notImplemented();
    }
  }

  private interface Job {
    Object call() throws Exception;
  }

  /** Runs [job] on the worker thread and answers [result] on the main one. */
  private void run(Result result, Job job) {
    try {
      worker.execute(
          () -> {
            try {
              final Object value = job.call();
              main.post(() -> result.success(value));
            } catch (Throwable e) {
              main.post(() -> result.error("tesseract", String.valueOf(e.getMessage()), null));
            }
          });
    } catch (RuntimeException e) {
      // The worker has shut down: the engine is detached.
      result.error("tesseract", "detached", null);
    }
  }

  /**
   * Loads the model [language] from the `tessdata` folder inside [dataPath]. A second call for the
   * same model is a no-op.
   */
  private Object init(String dataPath, String language) {
    final String key = dataPath + "|" + language;
    if (engine != null && key.equals(loaded)) return true;
    release();
    final TessBaseAPI api = new TessBaseAPI();
    if (!api.init(dataPath, language, TessBaseAPI.OEM_LSTM_ONLY)) {
      api.recycle();
      throw new IllegalStateException("could not load " + language + " from " + dataPath);
    }
    api.setPageSegMode(TessBaseAPI.PageSegMode.PSM_SINGLE_LINE);
    engine = api;
    loaded = key;
    return true;
  }

  /** Reads each 8-bit grayscale image in [lines] as one line of text. */
  private Object readLines(List<Map<String, Object>> lines) {
    if (engine == null) throw new IllegalStateException("not initialised");
    final List<String> out = new ArrayList<>();
    for (Map<String, Object> line : lines) {
      final byte[] bytes = (byte[]) line.get("bytes");
      final int width = ((Number) line.get("width")).intValue();
      final int height = ((Number) line.get("height")).intValue();
      if (bytes == null || width <= 0 || height <= 0 || bytes.length < width * height) {
        throw new IllegalArgumentException("bad line image");
      }
      engine.setImage(bytes, width, height, 1, width);
      final String text = engine.getUTF8Text();
      out.add(text == null ? "" : text.trim());
    }
    engine.clear();
    return out;
  }

  private void release() {
    if (engine != null) {
      engine.recycle();
      engine = null;
      loaded = null;
    }
  }
}
