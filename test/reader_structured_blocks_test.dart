import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('paged code wraps and every line survives page boundaries', (
    tester,
  ) async {
    final code =
        '${List.generate(45, (i) => i % 3 == 0 ? '' : '  line $i ${'long ' * 12}').join('\n')}\n';
    final layout = ReaderChapterLayout(
      title: '代码',
      content: ChapterContent(blocks: [ChapterCodeBlock(code)]),
      spec: _spec(ReaderPageMode.paged),
    );
    final fragments = layout.pages
        .expand((p) => p.fragments)
        .where((f) => f.block.isCode)
        .toList();
    expect(layout.pages.length, greaterThan(2));
    expect(fragments.map((f) => f.text).join(), code);
    expect(
      fragments
          .expand((f) => f.block.lines.sublist(f.firstLine, f.lastLine + 1))
          .length,
      layout.blocks.last.lines.length,
    );
    for (var page = 0; page < layout.pages.length; page++) {
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 300,
            height: 360,
            child: ReaderPagedView(
              key: ValueKey(page),
              layout: layout,
              pageIndex: page,
              hasPreviousChapter: false,
              hasNextChapter: false,
              onPageChanged: (_) {},
              onBoundary: (_) async {},
              onDragStart: () {},
              turnStyle: ReaderPageTurnStyle.none,
              backgroundColor: Colors.white,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'scroll EPUB fixture renders code with a themed monospace surface',
    (tester) async {
      final parsed = parseImportedBookBytes(
        fileName: 'fixture.epub',
        bytes: File('test/fixtures/structured_blocks.epub').readAsBytesSync(),
      );
      final content = ChapterContent.fromCacheText(parsed.chapters.single.text);
      final spec = _spec(ReaderPageMode.scroll);
      final layout = ReaderChapterLayout(
        title: parsed.chapters.single.title,
        content: content,
        spec: spec,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 300,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final block in layout.blocks)
                    SizedBox(
                      width: spec.width,
                      height: block.height,
                      child: ReaderBlockContent(block: block, spec: spec),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final code = layout.blocks.singleWhere((b) => b.isCode);
      expect(code.span.style!.fontFamily, 'monospace');
      final surface = tester.widget<ColoredBox>(
        find.byKey(ValueKey('reader-code-${code.index}')),
      );
      expect(surface.color, spec.blockBackground);
      expect(tester.takeException(), isNull);
    },
  );
}

ReaderLayoutSpec _spec(ReaderPageMode mode) => ReaderLayoutSpec(
  viewport: const Size(300, 360),
  textScaler: TextScaler.noScaling,
  preferences: ReaderPreferences(pageMode: mode),
  fontFamily: null,
);
