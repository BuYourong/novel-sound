import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {'count': 1, 'infos': []},
    },
  },
});

Future<void> _pump(
  WidgetTester tester, {
  required Future<void> Function(bool liked) digg,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderIdeasSheet(
          ideas: _ideas(),
          preset: ReaderThemePreset.light,
          loadComments: (_, _) async => const BookCommentPage(
            comments: [BookComment(id: 'c1', text: '评论', diggCount: 9)],
          ),
          diggLoader: (_, liked) => digg(liked),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('点赞先乐观加一，成功后保持选中状态', (tester) async {
    var likes = <bool>[];
    await _pump(tester, digg: (liked) async => likes.add(liked));

    final button = find.byKey(const ValueKey('reader_ideas_digg_c1'));
    expect(button, findsOneWidget);
    expect(find.text('9'), findsOneWidget);

    await tester.tap(button);
    await tester.pump();
    expect(find.text('10'), findsOneWidget);

    await tester.pumpAndSettle();
    expect(likes, [true]);
    expect(find.text('10'), findsOneWidget);
  });

  testWidgets('点赞失败恢复原计数并提示', (tester) async {
    await _pump(tester, digg: (_) async => throw Exception('network'));

    await tester.tap(find.byKey(const ValueKey('reader_ideas_digg_c1')));
    await tester.pumpAndSettle();

    expect(find.text('9'), findsOneWidget);
    expect(find.text('点赞失败，请稍后重试'), findsOneWidget);
  });
}
