import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../services/reader_highlight_rules.dart';
import '../../services/reader_characters.dart';
import '../../services/reader_preferences.dart';
import 'reader_theme.dart';

class _RuleMatch {
  const _RuleMatch(this.start, this.end, this.rule);
  final int start;
  final int end;
  final ReaderHighlightRule rule;
  bool get character => rule.config.text('_characterMode').isNotEmpty;
}

List<_RuleMatch> _decorationMatches(List<_RuleMatch> matches) {
  final rules = matches.where((match) => !match.character).toList();
  final edges = <int>{};
  for (final match in rules) {
    edges.addAll([match.start, match.end]);
  }
  final sorted = edges.toList()..sort();
  final result = <_RuleMatch>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final start = sorted[i];
    final end = sorted[i + 1];
    final active = rules
        .where((match) => match.start <= start && match.end >= end)
        .lastOrNull;
    if (active == null) continue;
    if (result.isNotEmpty &&
        identical(result.last.rule, active.rule) &&
        result.last.end == start) {
      final previous = result.removeLast();
      result.add(_RuleMatch(previous.start, end, active.rule));
    } else {
      result.add(_RuleMatch(start, end, active.rule));
    }
  }
  return [...result, ...matches.where((match) => match.character)];
}

List<_RuleMatch> _matches(
  String text,
  ReaderPreferences preferences, {
  required bool title,
  required int sourceStart,
  String? documentText,
}) {
  final matches = <_RuleMatch>[];
  for (final rule in [
    ...ReaderHighlightRuleStore.instance.effective(preferences.style),
    ...ReaderCharacterStore.instance.generatedRules(),
  ]) {
    if (!rule.appliesTo(title)) continue;
    final across =
        rule.config.flag('matchAcrossParagraphs') && documentText != null;
    final source = across ? documentText : text;
    final offset = across ? sourceStart : 0;
    for (final match in rule.expression.allMatches(source)) {
      final from = math.max(0, match.start - offset);
      final to = math.min(text.length, match.end - offset);
      if (to > from) matches.add(_RuleMatch(from, to, rule));
    }
  }
  return matches;
}

/// Used for both pagination measurement and the visible paragraph's span.
TextSpan buildReaderRuleSpan(
  String text,
  TextStyle style,
  ReaderPreferences preferences, {
  required bool title,
  required int sourceStart,
  String? documentText,
}) {
  final matches = _matches(
    text,
    preferences,
    title: title,
    sourceStart: sourceStart,
    documentText: documentText,
  );
  if (matches.isEmpty) return TextSpan(text: text, style: style);
  final edges = <int>{0, text.length};
  for (final match in matches) {
    edges.add(match.start);
    edges.add(match.end);
  }
  final sorted = edges.toList()..sort();
  final spans = <TextSpan>[];
  for (var i = 0; i < sorted.length - 1; i++) {
    final from = sorted[i];
    final to = sorted[i + 1];
    final active = matches
        .where((match) => match.start <= from && match.end >= to)
        .toList();
    final global = active.where((match) => !match.character).lastOrNull;
    var effective = global == null
        ? style
        : _ruleTextStyle(style, global.rule, preferences);
    for (final match in active.where((match) => match.character)) {
      final rule = match.rule;
      if (rule.config.text('_characterMode') != 'bold') continue;
      effective = _ruleTextStyle(effective, rule, preferences, character: true);
    }
    spans.add(TextSpan(text: text.substring(from, to), style: effective));
  }
  return TextSpan(style: style, children: spans);
}

TextStyle _ruleTextStyle(
  TextStyle style,
  ReaderHighlightRule rule,
  ReaderPreferences preferences, {
  bool character = false,
}) {
  final color = rule.color('textColor', preferences.themePreset.isDark);
  return style.copyWith(
    color: color == null ? null : Color(color),
    fontFamily: ReaderHighlightRuleStore.instance.fontFamily(
      rule.config.text('fontPath'),
    ),
    fontWeight:
        FontWeight.values[(rule.config.integer('fontWeight', 400) / 100)
                .round()
                .clamp(1, 9) -
            1],
    fontStyle:
        rule.config.flag('isItalic') ||
            (character && style.fontStyle == FontStyle.italic)
        ? FontStyle.italic
        : FontStyle.normal,
  );
}

/// Decorations are painted beneath glyphs, without inserting placeholders or
/// changing source offsets used by selection, narration and chapter anchors.
void paintReaderRuleDecorations(
  Canvas canvas,
  TextPainter painter,
  ReaderPreferences preferences, {
  required String text,
  required bool title,
  required int sourceStart,
  String? documentText,
  Offset offset = Offset.zero,
  double? fullWidth,
}) {
  final config = preferences.style;
  final leading = title ? 0 : 1;
  final decorations =
      _decorationMatches(
            _matches(
              text,
              preferences,
              title: title,
              sourceStart: sourceStart,
              documentText: documentText,
            ),
          )
          .map(
            (match) => (
              match: match,
              boxes: painter.getBoxesForSelection(
                TextSelection(
                  baseOffset: match.start + leading,
                  extentOffset: match.end + leading,
                ),
                boxHeightStyle: ui.BoxHeightStyle.tight,
              ),
            ),
          )
          .toList();
  canvas.save();
  canvas.translate(offset.dx, offset.dy);
  if (!title && config.flag('underline')) {
    final raw = preferences.themePreset.isDark
        ? config.values['underlineColorNight'] ?? '#ADADAD'
        : config.values['underlineColor'] ?? '#3E3D3B';
    final paint = Paint()
      ..color = readerRuleColor(raw, preferences.effectiveTextColor)
      ..strokeWidth = config.number('underlineHeight', 1).clamp(1, 20);
    final textBoxes = painter.getBoxesForSelection(
      TextSelection(baseOffset: leading, extentOffset: text.length + leading),
      boxHeightStyle: ui.BoxHeightStyle.tight,
    );
    for (final line in painter.computeLineMetrics()) {
      bool inLine(ui.TextBox box) =>
          box.toRect().center.dy >= line.baseline - line.ascent &&
          box.toRect().center.dy <= line.baseline + line.descent;
      final glyphs = textBoxes.where(inLine).toList();
      if (glyphs.isEmpty) continue;
      final x = config.flag('underlineExtend')
          ? 0.0
          : glyphs.map((box) => box.left).reduce(math.min);
      final end = config.flag('underlineExtend')
          ? (fullWidth ?? painter.width)
          : glyphs.map((box) => box.right).reduce(math.max);
      final y =
          line.baseline +
          line.descent +
          config.number('underlinePadding', 10).clamp(0, 20) -
          10;
      final blocked =
          decorations
              .where(
                (item) => item.match.rule.config.integer('underlineMode') != 0,
              )
              .expand((item) => item.boxes)
              .where(inLine)
              .map((box) => box.toRect())
              .toList()
            ..sort((a, b) => a.left.compareTo(b.left));
      void draw(double start, double stop) {
        if (stop <= start) return;
        _paintLine(
          canvas,
          Rect.fromLTRB(start, y, stop, y),
          paint,
          dashed:
              config.flag('dottedLine') &&
              preferences.themePreset != ReaderThemePreset.eink,
          dash: config.number('dottedBase', 6).clamp(1, 20),
          gap: config.number('dottedRatio', 6).clamp(1, 20),
        );
      }

      var cursor = x;
      for (final rect in blocked) {
        final left = rect.left.clamp(x, end);
        final right = rect.right.clamp(x, end);
        if (right <= cursor) continue;
        draw(cursor, left);
        cursor = math.max(cursor, right);
      }
      draw(cursor, end);
    }
  }
  final night = preferences.themePreset.isDark;
  for (final item in decorations) {
    final rule = item.match.rule;
    for (final box in item.boxes) {
      final rect = box.toRect();
      if (rect.isEmpty) continue;
      final background = rule.color('bgColor', night);
      if (background != null) {
        canvas.drawRect(rect, Paint()..color = Color(background));
      }
      final image = ReaderHighlightRuleStore.instance.image(
        rule.config.text('bgImage'),
      );
      if (image != null) _paintImage(canvas, rect, image, rule);
      final mode = rule.config.integer('underlineMode');
      if (mode == 0) continue;
      final color =
          rule.color('underlineColor', night) ??
          rule.color('textColor', night) ??
          preferences.effectiveTextColor.toARGB32();
      final paint = Paint()
        ..color = Color(color)
        ..strokeWidth = rule.config.number('underlineWidth', 1).clamp(.1, 10)
        ..style = PaintingStyle.stroke;
      final y =
          rect.bottom + rule.config.number('underlineOffset', 2).clamp(0, 20);
      final line = Rect.fromLTRB(rect.left, y, rect.right, y);
      if (mode == 5) {
        final picture = ReaderHighlightRuleStore.instance.svgPicture(
          rule.config.text('underlineSvgPath'),
          width: paint.strokeWidth,
        );
        if (picture != null) {
          canvas.saveLayer(
            Rect.fromLTWH(rect.left, y - 50, rect.width, 100),
            Paint()
              ..colorFilter = ColorFilter.mode(paint.color, BlendMode.srcIn),
          );
          canvas.translate(rect.left, y - 50);
          canvas.scale(rect.width / 100, 1);
          canvas.drawPicture(picture.picture);
          canvas.restore();
          continue;
        }
      }
      if (mode == 3) {
        final path = Path()..moveTo(line.left, y);
        var upward = true;
        for (var x = line.left; x < line.right; x += 6) {
          final next = math.min(x + 6, line.right);
          path.quadraticBezierTo(
            (x + next) / 2,
            y + (upward ? -3 : 3),
            next,
            y,
          );
          upward = !upward;
        }
        canvas.drawPath(path, paint);
      } else {
        _paintLine(canvas, line, paint, dashed: mode == 2, dash: 8, gap: 5);
        if (mode == 4) {
          _paintLine(canvas, line.translate(0, 3), paint);
        }
      }
    }
  }
  canvas.restore();
}

void _paintLine(
  Canvas canvas,
  Rect line,
  Paint paint, {
  bool dashed = false,
  double dash = 6,
  double gap = 6,
}) {
  if (!dashed) {
    canvas.drawLine(line.topLeft, line.topRight, paint);
    return;
  }
  for (var x = line.left; x < line.right; x += dash + gap) {
    canvas.drawLine(
      Offset(x, line.top),
      Offset(math.min(x + dash, line.right), line.top),
      paint,
    );
  }
}

void _paintImage(
  Canvas canvas,
  Rect rect,
  ui.Image image,
  ReaderHighlightRule rule,
) {
  final scale = rule.config.number('bgImageScale', 1).clamp(.1, 5.0);
  final source = Rect.fromLTWH(
    0,
    0,
    image.width.toDouble(),
    image.height.toDouble(),
  );
  final target = Rect.fromCenter(
    center: rect.center,
    width: rect.width * scale,
    height: rect.height * scale,
  );
  canvas.save();
  canvas.clipRect(rect);
  switch (rule.config.integer('bgImageFit')) {
    case 0:
      final tileWidth = math.max(1.0, image.width * scale);
      final tileHeight = math.max(1.0, image.height * scale);
      for (var y = rect.top; y < rect.bottom; y += tileHeight) {
        for (var x = rect.left; x < rect.right; x += tileWidth) {
          canvas.drawImageRect(
            image,
            source,
            Rect.fromLTWH(x, y, tileWidth, tileHeight),
            Paint(),
          );
        }
      }
    case 1:
      canvas.drawImageRect(image, source, target, Paint());
    case 3:
      final slices = Rect.fromLTRB(
        image.width * rule.config.number('npLeft', .1).clamp(0, .49),
        image.height * rule.config.number('npTop', .1).clamp(0, .49),
        image.width * (1 - rule.config.number('npRight', .1).clamp(0, .49)),
        image.height * (1 - rule.config.number('npBottom', .1).clamp(0, .49)),
      );
      canvas.drawImageNine(image, slices, target, Paint());
    default:
      final fitted = applyBoxFit(BoxFit.cover, source.size, target.size);
      canvas.drawImageRect(
        image,
        Alignment.center.inscribe(fitted.source, source),
        Alignment.center.inscribe(fitted.destination, target),
        Paint(),
      );
  }
  canvas.restore();
}

Color readerRuleColor(Object? raw, Color fallback) {
  if (raw is num) return Color(raw.toInt());
  if (raw is String) {
    var hex = raw.replaceFirst('#', '').replaceFirst('0x', '');
    if (hex.length == 6) hex = 'FF$hex';
    final value = int.tryParse(hex, radix: 16);
    if (value != null && hex.length == 8) return Color(value);
  }
  return fallback;
}
