part of 'reader_chapter_layout.dart';

TextStyle _codeStyle(ReaderLayoutSpec spec) => spec.bodyStyle.copyWith(
  fontFamily: switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => 'Menlo',
    TargetPlatform.windows => 'Consolas',
    _ => 'monospace',
  },
  letterSpacing: 0,
  fontWeight: FontWeight.normal,
);

ReaderContentBlock _measureCode(
  ChapterCodeBlock code, {
  required int index,
  required int start,
  required int legacyStart,
  required double top,
  required ReaderLayoutSpec spec,
}) {
  final span = TextSpan(text: code.text, style: _codeStyle(spec));
  final painter = TextPainter(
    text: span,
    textDirection: TextDirection.ltr,
    textScaler: spec.textScaler,
    locale: const Locale('zh', 'CN'),
  )..layout(minWidth: spec.width, maxWidth: spec.width);
  try {
    final metrics = painter.computeLineMetrics();
    final lines = <ReaderTextLine>[];
    var cursor = 0;
    for (var i = 0; i < metrics.length; i++) {
      final range = painter.getLineBoundary(TextPosition(offset: cursor));
      var end = range.end;
      // The newline belongs to the line before it, including blank lines and
      // the final newline. Page fragments then concatenate to the exact source.
      if (end < code.text.length && code.text.codeUnitAt(end) == 10) end++;
      final lineTop = i == 0 ? 0.0 : metrics[i].baseline - metrics[i].ascent;
      final bottom = i + 1 < metrics.length
          ? metrics[i + 1].baseline - metrics[i + 1].ascent
          : painter.height;
      lines.add(ReaderTextLine(cursor, end, lineTop, bottom));
      cursor = end;
    }
    return ReaderContentBlock(
      index: index,
      text: code.text,
      start: start,
      legacyStart: legacyStart,
      top: top,
      height: painter.height,
      span: span,
      align: TextAlign.start,
      lines: List.unmodifiable(lines),
      code: code,
    );
  } finally {
    painter.dispose();
  }
}
