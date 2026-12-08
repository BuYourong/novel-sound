import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/shelf_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  final shelf = ShelfStore.instance;
  final changes = <(String, bool)>[];

  setUp(() async {
    changes.clear();
    directory = await Directory.systemTemp.createTemp('fqapp-shelf-observer-');
    Hive.init(directory.path);
    await shelf.init();
    ShelfStore.userCollectionObserver = (item, collected) async {
      changes.add((item.seriesId ?? item.id, collected));
    };
  });

  tearDown(() async {
    ShelfStore.userCollectionObserver = null;
    await Hive.close();
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响测试结论。
    }
  });

  test(
    'user add remove toggle and undo notify, cloud import does not',
    () async {
      final item = MediaItem(
        id: '1001',
        seriesId: '1001',
        title: '短剧',
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: 'video',
      );

      await shelf.add(item);
      await shelf.toggle(item);
      await shelf.toggle(item);
      final record = shelf.records().single;
      await shelf.removeKeys([ShelfStore.keyOf(item)]);
      await shelf.restoreAll([record]);
      await shelf.importCloudFavorite(item, addedAt: DateTime(2026));

      expect(changes, [
        ('1001', true),
        ('1001', false),
        ('1001', true),
        ('1001', false),
        ('1001', true),
      ]);
    },
  );

  test(
    'delete intent is recorded before the local record disappears',
    () async {
      final item = MediaItem(
        id: '1001',
        seriesId: '1001',
        title: '短剧',
        cover: '',
        author: '',
        badge: '',
        ep: '',
        kind: 'video',
      );
      await shelf.add(item);
      var stillPresentWhenNotified = false;
      ShelfStore.userCollectionObserver = (item, collected) async {
        if (!collected) {
          stillPresentWhenNotified = shelf.containsItem(item);
        }
      };

      await shelf.removeKeys([ShelfStore.keyOf(item)]);

      expect(stillPresentWhenNotified, isTrue);
    },
  );

  test('book changes are not sent to the video account observer', () async {
    final book = MediaItem(
      id: '2001',
      title: '小说',
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );

    await shelf.add(book);
    await shelf.removeKeys([ShelfStore.keyOf(book)]);

    expect(changes, isEmpty);
  });
}
