import 'package:flutter/material.dart';
import 'package:passport_scanner/passport_scanner.dart';

/// What each recognizer read from the last frame or image, side by side:
/// the two MRZ lines as each gave them, whether they validated, which
/// reading was used, and how long each stage took.
///
/// Shown under a result while the Tesseract reader is being evaluated.
class EngineComparisonCard extends StatelessWidget {
  const EngineComparisonCard({super.key, required this.diagnostics});

  final MrzReadDiagnostics diagnostics;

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
