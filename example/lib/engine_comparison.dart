import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:passport_scanner/passport_scanner.dart';
import 'package:path_provider/path_provider.dart';

/// What each recognizer read from the last frame or image, side by side:
/// the two MRZ lines as each gave them, whether they validated, which
/// reading was used, and how long each stage took.
///
/// Shown under a result while the Tesseract reader is being evaluated.
class EngineComparisonCard extends StatelessWidget {
  const EngineComparisonCard({
    super.key,
    required this.diagnostics,
    this.tally,
  });

  final MrzReadDiagnostics diagnostics;

  /// How the recognizers did over the whole camera scan, when there was one.
  final ReadTally? tally;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final d = diagnostics;
    final used = switch (d.engine) {
      MrzEngine.tesseract => 'Result taken from Tesseract',
      MrzEngine.mlKit => 'Result taken from ML Kit',
      null => 'Neither reading was used',
    };

    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: colors.outlineVariant),
      ),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.compare_arrows_rounded,
                size: 18,
                color: colors.primary,
              ),
              const SizedBox(width: 10),
              Text(
                'RECOGNIZERS',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.primary,
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(used, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 14),
          _Reading(
            label: 'Tesseract',
            lines: d.tesseractLines,
            other: d.mlKitLines,
            valid: d.tesseractResult != null,
          ),
          const SizedBox(height: 14),
          _Reading(
            label: 'ML Kit',
            lines: d.mlKitLines,
            other: d.tesseractLines,
            valid: d.mlKitResult != null,
          ),
          const SizedBox(height: 14),
          if (tally != null) ...[
            Text(tally!.summary, style: theme.textTheme.bodySmall),
            const SizedBox(height: 6),
          ],
          Text(
            'ML Kit ${d.mlKitTime.inMilliseconds} ms · '
            'line preparation ${d.preparationTime.inMilliseconds} ms · '
            'Tesseract ${d.tesseractTime.inMilliseconds} ms',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// One recognizer's two lines, with the characters that differ from the
/// [other] recognizer's highlighted.
class _Reading extends StatelessWidget {
  const _Reading({
    required this.label,
    required this.lines,
    required this.other,
    required this.valid,
  });

  final String label;

  /// `null` when the recognizer did not run.
  final List<String>? lines;
  final List<String>? other;
  final bool valid;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final lines = this.lines;
    final status = lines == null
        ? 'did not run'
        : valid
        ? 'valid'
        : 'rejected';
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Menlo', 'Courier'],
      fontSize: 13,
      height: 1.4,
      color: colors.onSurface,
    );
    final differs = mono.copyWith(
      color: colors.onErrorContainer,
      backgroundColor: colors.errorContainer,
      fontWeight: FontWeight.w700,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: theme.textTheme.titleSmall),
            const SizedBox(width: 8),
            Text(
              status,
              style: theme.textTheme.labelMedium?.copyWith(
                color: lines != null && !valid
                    ? colors.error
                    : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        if (lines != null) ...[
          const SizedBox(height: 4),
          // 44 monospace characters do not fit a phone's width at a
          // readable size; the lines are scaled down to fit instead.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (n, line) in lines.indexed)
                  Text.rich(
                    TextSpan(
                      children: [
                        for (var i = 0; i < line.length; i++)
                          TextSpan(
                            text: line[i],
                            style: _differs(n, i, line) ? differs : mono,
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// Whether character [i] of line [n] differs from the other reading; only
  /// meaningful when the two lines are equally long.
  bool _differs(int n, int i, String line) {
    final other = this.other;
    if (other == null || n >= other.length) return false;
    if (other[n].length != line.length) return false;
    return other[n][i] != line[i];
  }
}

/// Counts, over one camera scan, how often each recognizer's reading passed
/// the check digits and how often each was the one used.
class ReadTally {
  int frames = 0;
  int tesseractValid = 0;
  int mlKitValid = 0;
  int tesseractUsed = 0;
  int mlKitUsed = 0;
  int tesseractMs = 0;
  int preparationMs = 0;
  int _tesseractRuns = 0;

  /// Counts one frame and returns a log line for it.
  ///
  /// The line carries no MRZ text, only what is needed to compare the
  /// recognizers: validity, line lengths, timings and the single characters
  /// on which the two readings disagree.
  String add(MrzReadDiagnostics d) {
    frames++;
    if (d.tesseractResult != null) tesseractValid++;
    if (d.mlKitResult != null) mlKitValid++;
    if (d.engine == MrzEngine.tesseract) tesseractUsed++;
    if (d.engine == MrzEngine.mlKit) mlKitUsed++;
    final t = d.tesseractLines;
    if (t != null) {
      _tesseractRuns++;
      tesseractMs += d.tesseractTime.inMilliseconds;
      preparationMs += d.preparationTime.inMilliseconds;
    }

    String lengths(List<String> lines) =>
        lines.map((l) => l.replaceAll(' ', '').length).join('/');
    final used = switch (d.engine) {
      MrzEngine.tesseract => 'Tesseract',
      MrzEngine.mlKit => 'ML Kit',
      null => 'none',
    };
    final tesseract = t == null
        ? 'did not run'
        : '${d.tesseractResult != null ? 'valid' : 'rejected'} '
              'len ${lengths(t)} '
              '(cut ${d.preparationTime.inMilliseconds} ms, '
              'read ${d.tesseractTime.inMilliseconds} ms)';
    final mlKit =
        '${d.mlKitResult != null ? 'valid' : 'rejected'} '
        'len ${lengths(d.mlKitLines)} (${d.mlKitTime.inMilliseconds} ms)';
    return '[recognizers] frame $frames used $used | Tesseract $tesseract | '
        'ML Kit $mlKit | ${_differences(t, d.mlKitLines)}';
  }

  /// One line for the card and the log.
  String get summary {
    final average = _tesseractRuns == 0
        ? ''
        : ' Tesseract averaged ${tesseractMs ~/ _tesseractRuns} ms a frame, '
              'line preparation ${preparationMs ~/ _tesseractRuns} ms.';
    return 'Over $frames frames with an MRZ: Tesseract valid on '
        '$tesseractValid and used on $tesseractUsed, ML Kit valid on '
        '$mlKitValid and used on $mlKitUsed.$average';
  }

  /// Where the two readings disagree, as single characters: `1:14 T< MK`
  /// is line 1, column 14, Tesseract `<`, ML Kit `K`.
  static String _differences(List<String>? tesseract, List<String> mlKit) {
    if (tesseract == null) return 'nothing to compare';
    final out = <String>[];
    for (var n = 0; n < tesseract.length && n < mlKit.length; n++) {
      final t = tesseract[n].replaceAll(' ', '');
      final m = mlKit[n];
      if (t.length != m.length) {
        out.add('line ${n + 1} lengths differ');
        continue;
      }
      var listed = 0;
      for (var i = 0; i < t.length; i++) {
        if (t[i] == m[i]) continue;
        if (++listed > 8) {
          out.add('line ${n + 1} more');
          break;
        }
        out.add('${n + 1}:${i + 1} T${t[i]} M${m[i]}');
      }
    }
    return out.isEmpty ? 'readings identical' : 'differ at ${out.join(', ')}';
  }
}

/// Saves, in debug builds only, the part of every camera frame the MRZ lines
/// were cut from, with what each recognizer read, so the frames can be
/// replayed on a desktop while the line preparation is tuned.
///
/// The files hold the MRZ of whatever was scanned. They stay in the app's
/// own documents folder (`mrz_frames/<scan>/`) until the app is uninstalled
/// or its data cleared.
class FrameRecorder {
  FrameRecorder() : _scan = DateTime.now().millisecondsSinceEpoch.toString();

  final String _scan;
  Future<Directory>? _folder;
  int _count = 0;

  /// Saves one frame; does nothing in release and profile builds.
  Future<void> save(MrzReadDiagnostics d) async {
    final preparation = d.preparation;
    if (!kDebugMode || preparation == null) return;
    final n = (++_count).toString().padLeft(3, '0');
    try {
      final folder = await (_folder ??= _create());
      await File(
        '${folder.path}/$n.gray',
      ).writeAsBytes(preparation.source.bytes);
      await File('${folder.path}/$n.json').writeAsString(
        jsonEncode({
          ...preparation.describe(),
          'mlKitLines': d.mlKitLines,
          'mlKitValid': d.mlKitResult != null,
          'tesseractLines': d.tesseractLines,
          'tesseractValid': d.tesseractResult != null,
          'engine': d.engine?.name,
        }),
      );
    } catch (e) {
      debugPrint('[recognizers] frame not saved: $e');
    }
  }

  Future<Directory> _create() async {
    final documents = await getApplicationDocumentsDirectory();
    final folder = Directory('${documents.path}/mrz_frames/$_scan');
    await folder.create(recursive: true);
    debugPrint('[recognizers] saving frames to ${folder.path}');
    return folder;
  }
}
