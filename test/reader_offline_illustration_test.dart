import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_illustration_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/legacy_encrypted_hive_migration.dart';
import 'package:fqapp/services/secure_key_provider.dart';

import 'package:fqapp/widgets/reader/reader_downloaded_illustration.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const _url = 'https://images.example.test/a.png?variant=original';
const _renewed = '$_url&x-expires=1&x-signature=rotated';
const _png64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAAXNSR0IArs4c6QAAAARnQU1B'
    'AACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAANSURBVBhXYzhRpfAfAAXSAmJvIf/r'
    'AAAAAElFTkSuQmCC';
final _book = CachedBook(
  id: 'book',
  title: '测试书',
  chapters: [Chapter(itemId: 'chapter', title: '正文', volumeName: '')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  late ChapterCacheStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('fqapp-offline-illustration-');
    Hive.init(dir.path);

    store = ChapterCacheStore();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  ChapterDownload batch() => ChapterDownload(
    cache: store,
    book: _book,
    loader: (_) async => ChapterContent(
      blocks: const [
        ChapterParagraph('测试正文'),
        ChapterImage(url: _url),
      ],
    ).toCacheText(),
  );

  testWidgets('downloaded illustration renders after reopening while offline', (
    tester,
  ) async {
    final png = base64Decode(_png64);
    var requests = 0;
    final download = batch();
    await tester.runAsync(() async {
      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () => MockClient((request) async {
          expect(request.url.toString(), _url);
          requests++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      expect(download.value.incompleteImages, 0);
      expect(requests, 1);
      await Hive.close();
      store = ChapterCacheStore();
      expect(await store.offlineIllustration('book', 'chapter', _renewed), png);
      expect(
        await store.offlineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png?variant=other',
        ),
        isNull,
      );
    });

    var offlineAttempts = 0;
    final previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _Disconnected(() => offlineAttempts++);
    addTearDown(() => HttpOverrides.global = previousOverrides);
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              height: 260,
              child: ReaderDownloadedIllustration(
                image: const ChapterImage(url: _renewed),
                scope: (cache: store, bookId: 'book', chapterId: 'chapter'),
              ),
            ),
          ),
        ),
      ),
    );
    await _expectPainted(tester, find.byType(RawImage));
    await tester.tap(find.byType(ReaderDownloadedIllustration));
    await tester.pumpAndSettle();
    final viewer = find.byKey(const ValueKey('reader-illustration-viewer'));
    expect(viewer, findsOneWidget);
    await _expectPainted(
      tester,
      find.descendant(of: viewer, matching: find.byType(RawImage)),
    );
    expect(offlineAttempts, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Hive.close().timeout(const Duration(seconds: 10)),
    );
    download.dispose();
  });

  test('startup migration preserves downloaded image bytes', () async {
    const boxName = 'chapter_offline_images_v1';
    const encryptedName = '${boxName}_enc';
    final png = base64Decode(_png64);
    await store.write(
      bookId: 'book',
      chapterId: 'chapter',
      title: '正文',
      text: '章节',
      pinned: true,
    );
    expect(
      await store.saveOfflineIllustration('book', 'chapter', _url, png),
      isTrue,
    );
    final imageKey = Hive.lazyBox<Uint8List>(boxName).keys.single;
    await Hive.close();
    await Hive.deleteBoxFromDisk(boxName);

    final key = List<int>.generate(32, (i) => i);
    final encrypted = await Hive.openLazyBox<Uint8List>(
      encryptedName,
      encryptionCipher: HiveAesCipher(key),
    );
    await encrypted.put(imageKey, png);
    await encrypted.close();
    final storage = InMemorySecureKeyStorage();
    await storage.write(SecureKeyProvider.hiveBoxKeyName, base64Encode(key));
    await LegacyEncryptedHiveMigration.run(
      keys: SecureKeyProvider(storage: storage),
    );

    store = ChapterCacheStore();
    expect(await store.offlineIllustration('book', 'chapter', _renewed), png);
    expect(await Hive.boxExists(encryptedName), isFalse);
  });

  test(
    'invalid responses retain text and leave the illustration retryable',
    () async {
      final download = batch();
      addTearDown(download.dispose);
      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () =>
            MockClient((_) async => http.Response('<html>expired</html>', 200)),
      );
      expect(download.value.completed, 1);
      expect(download.value.incompleteImages, 1);
      expect(await store.read(bookId: 'book', chapterId: 'chapter'), isNotNull);
      expect(await store.offlineIllustration('book', 'chapter', _url), isNull);
    },
  );

  test('clearing one book removes only its offline illustrations', () async {
    final png = base64Decode(_png64);
    for (final book in ['book', 'other']) {
      await store.write(
        bookId: book,
        chapterId: 'chapter',
        title: '正文',
        text: '章节',
        pinned: true,
      );
      expect(
        await store.saveOfflineIllustration(book, 'chapter', _url, png),
        isTrue,
      );
    }
    await store.clear(bookId: 'book');
    expect(await store.offlineIllustration('book', 'chapter', _url), isNull);
    expect(
      await store.saveOfflineIllustration('book', 'chapter', _url, png),
      isFalse,
    );
    expect(await store.offlineIllustration('other', 'chapter', _url), png);
  });

  test(
    'downloadChapterIllustration times out when send hangs before abort attaches',
    () async {
      final hanging = _HangingSendClient();
      addTearDown(hanging.close);
      await expectLater(
        downloadChapterIllustration(
          hanging,
          _url,
          timeout: const Duration(milliseconds: 120),
        ),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'downloadChapterIllustration times out on a real stalled body stream',
    () async {
      final savedOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = savedOverrides);

      final stall = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        if (!stall.isCompleted) stall.complete();
        await server.close(force: true);
      });
      server.listen((request) async {
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add([0x89, 0x50, 0x4e, 0x47]);
        await request.response.flush();
        await stall.future;
      });

      final client = http.Client();
      addTearDown(client.close);
      await expectLater(
        downloadChapterIllustration(
          client,
          'http://127.0.0.1:${server.port}/stalled.png',
          timeout: const Duration(seconds: 2),
          chunkTimeout: const Duration(milliseconds: 150),
        ),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test(
    'offline illustrations count toward cached byte stats and respect total budget',
    () async {
      final budgeted = ChapterCacheStore(maxOfflineImageBytes: 200);
      await budgeted.write(
        bookId: 'book',
        chapterId: 'chapter',
        title: '正文',
        text: '章节正文',
        pinned: true,
      );
      final textOnlyBytes = (await budgeted.stats(bookId: 'book')).byteCount;
      expect(textOnlyBytes, greaterThan(0));

      final imgA = Uint8List.fromList(List.filled(80, 1));
      final imgB = Uint8List.fromList(List.filled(150, 2));
      expect(
        await budgeted.saveOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png',
          imgA,
        ),
        isTrue,
      );
      expect(
        (await budgeted.stats(bookId: 'book')).byteCount,
        textOnlyBytes + 80,
      );
      expect(
        (await budgeted.books()).single.stats.byteCount,
        textOnlyBytes + 80,
      );
      expect(
        (await budgeted.verifiedBooks()).single.stats.byteCount,
        textOnlyBytes + 80,
      );

      // 80 + 150 > 200 budget -> rejected without overwriting existing bytes.
      expect(
        await budgeted.saveOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/b.png',
          imgB,
        ),
        isFalse,
      );
      expect(
        (await budgeted.stats(bookId: 'book')).byteCount,
        textOnlyBytes + 80,
      );

      expect(
        await budgeted.removeOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/a.png',
        ),
        isTrue,
      );
      expect((await budgeted.stats(bookId: 'book')).byteCount, textOnlyBytes);
      expect(
        await budgeted.saveOfflineIllustration(
          'book',
          'chapter',
          'https://images.example.test/b.png',
          imgB,
        ),
        isTrue,
      );
      expect(
        (await budgeted.stats(bookId: 'book')).byteCount,
        textOnlyBytes + 150,
      );
    },
  );

  test(
    'Windows missing HEIF decoder reports explicit extension hint on batch download',
    () async {
      const heicChannel = MethodChannel('fqapp/heic_images');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(heicChannel, (_) async {
        throw MissingPluginException('missing heif');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(heicChannel, null));

      final heifBytes = Uint8List.fromList([
        0x00, 0x00, 0x00, 0x18,
        0x66, 0x74, 0x79, 0x70, // 'ftyp'
        0x68, 0x65, 0x69, 0x63, // 'heic'
        0x00, 0x00, 0x00, 0x00,
        0x6d, 0x69, 0x66, 0x31, // 'mif1'
        0x00, 0x00, 0x00, 0x00,
      ]);
      final download = ChapterDownload(
        cache: store,
        book: _book,
        loader: (_) async => ChapterContent(
          blocks: const [
            ChapterParagraph('测试正文'),
            ChapterImage(url: 'https://images.example.test/c.heic'),
          ],
        ).toCacheText(),
      );
      addTearDown(download.dispose);

      await http.runWithClient(
        () =>
            download.start(startIndex: 0, count: 1, includeIllustrations: true),
        () => MockClient((_) async => http.Response.bytes(heifBytes, 200)),
      );
      expect(download.value.completed, 1);
      expect(download.value.incompleteImages, 1);
      expect(download.value.message, contains('Microsoft Store'));
      expect(download.value.message, contains('HEIF'));
    },
    skip: !Platform.isWindows,
  );
}

class _HangingSendClient extends http.BaseClient {
  final Completer<http.StreamedResponse> _never =
      Completer<http.StreamedResponse>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _never.future;
}

Future<void> _expectPainted(WidgetTester tester, Finder image) async {
  bool ready() =>
      tester.widgetList<RawImage>(image).any((raw) => raw.image != null);
  final watch = Stopwatch()..start();
  while (!ready() && watch.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(
    ready(),
    isTrue,
    reason: 'Expected a decoded frame in the offline reader',
  );
}

class _Disconnected extends HttpOverrides {
  _Disconnected(this.onAttempt);
  final void Function() onAttempt;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    onAttempt();
    throw const SocketException('offline');
  }
}
