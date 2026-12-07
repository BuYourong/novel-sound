import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/reader_config_values.dart';
import '../../services/reader_epub_document.dart';
import '../../services/reader_preferences.dart';
import 'reader_theme.dart';

@immutable
class ReaderEpubPosition {
  const ReaderEpubPosition({
    required this.sectionIndex,
    required this.textOffset,
    required this.pageIndex,
    required this.pageCount,
    required this.textLength,
  });
  final int sectionIndex, textOffset, pageIndex, pageCount, textLength;
  factory ReaderEpubPosition.fromJson(Map raw) => ReaderEpubPosition(
    sectionIndex: (raw['section'] as num?)?.toInt() ?? 0,
    textOffset: (raw['offset'] as num?)?.toInt() ?? 0,
    pageIndex: (raw['pageIndex'] as num?)?.toInt() ?? 0,
    pageCount: (raw['pageCount'] as num?)?.toInt() ?? 1,
    textLength: (raw['textLength'] as num?)?.toInt() ?? 0,
  );
}

@immutable
class ReaderEpubSelection {
  const ReaderEpubSelection({
    required this.text,
    required this.start,
    required this.end,
  });
  final String text;
  final int start, end;
}

class ReaderEpubController {
  MethodChannel? _channel;
  Future<void> _command(
    String name, [
    Map<String, dynamic> values = const {},
  ]) async {
    await _channel?.invokeMethod<void>('command', {'name': name, ...values});
  }

  Future<void> nextPage() => _command('next');
  Future<void> previousPage() => _command('previous');
  Future<void> goTo(int sectionIndex, {int textOffset = 0}) =>
      _command('goTo', {'section': sectionIndex, 'offset': textOffset});
  Future<void> clearSelection() => _command('clearSelection');
  Future<void> refresh() => _command('refresh');
}

class ReaderEpubSurface extends StatefulWidget {
  const ReaderEpubSurface({
    super.key,
    required this.document,
    required this.preferences,
    required this.features,
    required this.onPosition,
    this.controller,
    this.sectionIndex = 0,
    this.initialTextOffset = 0,
    this.onSelection,
    this.onMenu,
    this.onImageTap,
    this.onError,
    this.imageClick = true,
  });
  final ReaderEpubDocument document;
  final ReaderPreferences preferences;
  final ReaderConfigValues features;
  final ReaderEpubController? controller;
  final int sectionIndex, initialTextOffset;
  final ValueChanged<ReaderEpubPosition> onPosition;
  final ValueChanged<ReaderEpubSelection>? onSelection;
  final VoidCallback? onMenu;
  final ValueChanged<String>? onImageTap;
  final ValueChanged<String>? onError;
  final bool imageClick;
  @override
  State<ReaderEpubSurface> createState() => _ReaderEpubSurfaceState();
}

class _ReaderEpubSurfaceState extends State<ReaderEpubSurface> {
  MethodChannel? _channel;
  String _lastOptions = '';
  String _color(Color value) {
    final argb = value.toARGB32();
    final alpha = argb >> 24 & 255;
    if (alpha == 255)
      return '#${(argb & 0xffffff).toRadixString(16).padLeft(6, '0')}';
    return 'rgba(${argb >> 16 & 255},${argb >> 8 & 255},${argb & 255},${alpha / 255})';
  }

  Map<String, dynamic> _options(Size size) {
    final p = widget.preferences;
    return {
      'fontSize': p.fontSize,
      'fontWeight': p.fontWeight,
      'fontPath': p.fontPath,
      'titleFontPath': p.style.text('titleFont'),
      'fontFamily': p.builtinSerifFont ? 'serif' : 'sans-serif',
      'lineHeight': p.lineHeight,
      'letterSpacing': p.letterSpacing,
      'paragraphSpacing': p.paragraphSpacing / 10,
      'indent': p.paragraphIndentCount,
      'justify': p.justifyText,
      'color': _color(p.effectiveTextColor),
      'accentColor': _color(p.effectiveAccentColor),
      'background': _color(p.effectiveBackgroundColor),
      'paddingLeft': p.paddingLeft,
      'paddingRight': p.paddingRight,
      'paddingTop': p.paddingTop,
      'paddingBottom': p.paddingBottom,
      'paged': p.pageMode == ReaderPageMode.paged,
      'columns': p.columnsFor(size),
      'titleSize': p.titleSize,
      'titleColor': _color(p.effectiveTitleColor),
      'titleWeight': p.style.integer('titleBold', 400) == 0
          ? 400
          : p.style.integer('titleBold', 400),
      'titleLineHeight': p.style.number('titleLineSpacingExtra', 12) / 10,
      'titleTop': p.style.number('titleTopSpacing'),
      'titleBottom': p.style.number('titleBottomSpacing'),
      'titleHidden': p.titleAlignment == ReaderTitleAlignment.hidden,
      'titleAlign': p.titleAlignment == ReaderTitleAlignment.center
          ? 'center'
          : 'start',
      'features': {
        for (final key in [
          'publisher',
          'font',
          'size',
          'color',
          'decoration',
          'paragraph',
          'title',
          'initial',
        ])
          key: widget.features.flag(key, true),
      },
      'imageClick': widget.imageClick,
    };
  }

  Future<void> _created(int id, Size size) async {
    final channel = MethodChannel('fqapp/reader_epub/$id');
    _channel = channel;
    widget.controller?._channel = channel;
    channel.setMethodCallHandler((call) async {
      if (!mounted || call.method != 'event') return;
      final data = call.arguments is String
          ? jsonDecode(call.arguments as String)
          : call.arguments;
      if (data is! Map) return;
      switch (data['type']) {
        case 'position':
          widget.onPosition(ReaderEpubPosition.fromJson(data));
        case 'selection':
          widget.onSelection?.call(
            ReaderEpubSelection(
              text: data['text']?.toString() ?? '',
              start: (data['start'] as num?)?.toInt() ?? 0,
              end: (data['end'] as num?)?.toInt() ?? 0,
            ),
          );
        case 'menu':
          widget.onMenu?.call();
        case 'image':
          final url = data['url']?.toString() ?? '';
          if (widget.onImageTap != null) {
            widget.onImageTap!(url);
          } else {
            _showImage(url);
          }
        case 'error':
          widget.onError?.call(data['message']?.toString() ?? 'EPUB排版失败');
      }
    });
    await channel.invokeMethod<void>('apply', _options(size));
  }

  void _showImage(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host != 'reader.fqapp.invalid') return;
    final root = Directory(widget.document.directory).absolute.path;
    final image = File(
      '$root${Platform.pathSeparator}${uri.pathSegments.join(Platform.pathSeparator)}',
    ).absolute;
    if (!image.path.startsWith('$root${Platform.pathSeparator}') ||
        uri.pathSegments.contains('..')) {
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Stack(
          children: [
            Positioned.fill(
              child: InteractiveViewer(
                minScale: .5,
                maxScale: 5,
                child: Image.file(image, fit: BoxFit.contain),
              ),
            ),
            Positioned(
              top: 16,
              right: 16,
              child: SafeArea(
                child: IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(ReaderEpubSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._channel = null;
      widget.controller?._channel = _channel;
    }
    if (oldWidget.sectionIndex != widget.sectionIndex) {
      _channel?.invokeMethod<void>('command', {
        'name': 'goTo',
        'section': widget.sectionIndex,
        'offset': widget.initialTextOffset,
      });
    }
  }

  @override
  void dispose() {
    widget.controller?._channel = null;
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return const Center(child: Text('原书排版目前由 Android 阅读引擎提供'));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final options = _options(size);
        final signature = jsonEncode(options);
        if (_channel case final channel? when signature != _lastOptions) {
          _lastOptions = signature;
          channel.invokeMethod<void>('apply', options);
        }
        return AndroidView(
          viewType: 'fqapp/reader_epub',
          creationParamsCodec: const StandardMessageCodec(),
          creationParams: {
            ...widget.document.toJson(),
            'section': widget.sectionIndex,
            'offset': widget.initialTextOffset,
            'options': options,
          },
          onPlatformViewCreated: (id) => _created(id, size),
        );
      },
    );
  }
}
