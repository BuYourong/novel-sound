import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

import 'chapter_text_formatter.dart';
import 'imported_book_store.dart';

@immutable
class ReaderEpubSection {
  const ReaderEpubSection({required this.path, required this.title});
  final String path;
  final String title;
  Map<String, dynamic> toJson() => {'path': path, 'title': title};
}

@immutable
class ReaderEpubDocument {
  const ReaderEpubDocument({
    required this.bookId,
    required this.title,
    required this.directory,
    required this.sections,
  });
  final String bookId;
  final String title;
  final String directory;
  final List<ReaderEpubSection> sections;
  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'title': title,
    'directory': directory,
    'sections': sections.map((section) => section.toJson()).toList(),
  };
}

class ReaderEpubDocumentStore {
  ReaderEpubDocumentStore._();
  static final instance = ReaderEpubDocumentStore._();
  final _pending = <String, Future<ReaderEpubDocument>>{};

  Future<ReaderEpubDocument?> prepare(String bookId) =>
      ImportedBookStore.instance.epubDocument(bookId);

  Future<ReaderEpubDocument> prepareSource({
    required String bookId,
    required File source,
    required String title,
    required List<String> chapterTitles,
  }) {
    return _pending
        .putIfAbsent(
          bookId,
          () => _prepare(bookId, source, title, chapterTitles),
        )
        .whenComplete(() => _pending.remove(bookId));
  }

  Future<ReaderEpubDocument> _prepare(
    String bookId,
    File source,
    String title,
    List<String> chapterTitles,
  ) async {
    final directory = Directory(
      '${source.parent.path}${Platform.pathSeparator}epub-resources-v1',
    );
    final marker = File(
      '${directory.path}${Platform.pathSeparator}publication.json',
    );
    final stat = await source.stat();
    if (await marker.exists()) {
      try {
        final data = jsonDecode(await marker.readAsString()) as Map;
        if (data['sourceSize'] == stat.size &&
            data['sourceModified'] == stat.modified.millisecondsSinceEpoch) {
          final sections = (data['sections'] as List)
              .map(
                (raw) => ReaderEpubSection(
                  path: raw['path'] as String,
                  title: raw['title'] as String,
                ),
              )
              .toList();
          if (sections.isNotEmpty) {
            return ReaderEpubDocument(
              bookId: bookId,
              title: title,
              directory: directory.path,
              sections: sections,
            );
          }
        }
      } catch (_) {
        /* Rebuild an incomplete extraction from the retained source. */
      }
    }
    final files = await compute(_unpackReaderEpub, await source.readAsBytes());
    await directory.create(recursive: true);
    for (final entry in files.resources.entries) {
      final file = File(
        '${directory.path}${Platform.pathSeparator}${entry.key.replaceAll('/', Platform.pathSeparator)}',
      );
      final resolvedRoot = directory.absolute.path;
      if (!file.absolute.path.startsWith(
        '$resolvedRoot${Platform.pathSeparator}',
      )) {
        throw const FormatException('EPUB资源路径无效');
      }
      await file.parent.create(recursive: true);
      await file.writeAsBytes(entry.value, flush: true);
    }
    final sections = <ReaderEpubSection>[
      for (var i = 0; i < files.sections.length; i++)
        ReaderEpubSection(
          path: files.sections[i].path,
          title: i < chapterTitles.length
              ? chapterTitles[i]
              : files.sections[i].title,
        ),
    ];
    if (sections.isEmpty) throw const FormatException('EPUB没有可排版的章节');
    await marker.writeAsString(
      jsonEncode({
        'sourceSize': stat.size,
        'sourceModified': stat.modified.millisecondsSinceEpoch,
        'sections': sections.map((section) => section.toJson()).toList(),
      }),
      flush: true,
    );
    return ReaderEpubDocument(
      bookId: bookId,
      title: title,
      directory: directory.path,
      sections: sections,
    );
  }
}

class _ReaderEpubFiles {
  const _ReaderEpubFiles(this.resources, this.sections);
  final Map<String, Uint8List> resources;
  final List<ReaderEpubSection> sections;
}

String _safeEpubPath(String base, String href) {
  final uri = Uri.tryParse(href);
  if (uri == null || uri.hasScheme || uri.hasAuthority) return '';
  if (uri.path.startsWith('/')) return '';
  final joined = Uri(path: base.isEmpty ? '' : '$base/').resolveUri(uri).path;
  final segments = joined.split('/');
  if (joined.startsWith('/') ||
      joined.contains('\\') ||
      segments.contains('..') ||
      segments.contains('.')) {
    return '';
  }
  return joined;
}

_ReaderEpubFiles _unpackReaderEpub(Uint8List bytes) {
  if (bytes.length > 32 * 1024 * 1024) {
    throw const FormatException('EPUB超过32MB');
  }
  final archive = ZipDecoder().decodeBytes(bytes, verify: true);
  if (archive.length > 4000) throw const FormatException('EPUB资源数量超过限制');
  final resources = <String, Uint8List>{};
  var expanded = 0;
  for (final entry in archive) {
    if (!entry.isFile) continue;
    final name = entry.name;
    if (name.startsWith('/') ||
        name.contains('\\') ||
        name
            .split('/')
            .any((part) => part == '..' || part == '.' || part.contains(':'))) {
      throw const FormatException('EPUB资源路径无效');
    }
    expanded += entry.size;
    if (expanded > 64 * 1024 * 1024 || entry.size > 32 * 1024 * 1024) {
      throw const FormatException('EPUB解压资源超过限制');
    }
    resources[name] = Uint8List.fromList(entry.content);
  }
  String source(String path) =>
      utf8.decode(resources[path] ?? const [], allowMalformed: true);
  final container = XmlDocument.parse(source('META-INF/container.xml'));
  final package = container.descendants
      .whereType<XmlElement>()
      .where((e) => e.localName == 'rootfile')
      .firstOrNull
      ?.getAttribute('full-path');
  if (package == null || !resources.containsKey(package)) {
    throw const FormatException('EPUB目录无效');
  }
  final opf = XmlDocument.parse(source(package));
  final elements = opf.descendants.whereType<XmlElement>();
  final manifest = {
    for (final e in elements.where((e) => e.localName == 'item'))
      e.getAttribute('id'): e.getAttribute('href'),
  };
  final base = package.contains('/')
      ? package.substring(0, package.lastIndexOf('/'))
      : '';
  final sections = <ReaderEpubSection>[];
  for (final e in elements.where((e) => e.localName == 'itemref')) {
    final href = manifest[e.getAttribute('idref')];
    if (href == null) continue;
    final path = _safeEpubPath(base, href);
    if (path.isEmpty || !resources.containsKey(path)) continue;
    final document = html.parse(source(path));
    final body = document.body;
    if (body == null) continue;
    for (final hidden in body.querySelectorAll('nav')) {
      hidden.remove();
    }
    final title = body.querySelector('h1,h2,h3,h4,h5,h6')?.text.trim() ?? '';
    final content = parseChapterContent(source(path), parsedBody: body);
    if (content.isEmpty ||
        title.isNotEmpty && content.withoutLeadingTitle(title).isEmpty) {
      continue;
    }
    sections.add(
      ReaderEpubSection(
        path: path,
        title: title.isEmpty ? '第${sections.length + 1}章' : title,
      ),
    );
    // Publication scripts and active embeds are not needed for book layout.
    for (final active in document.querySelectorAll(
      'script,iframe,object,embed,base',
    )) {
      active.remove();
    }
    for (final node in document.querySelectorAll('*')) {
      node.attributes.removeWhere(
        (key, _) => key.toString().toLowerCase().startsWith('on'),
      );
    }
    resources[path] = Uint8List.fromList(utf8.encode(document.outerHtml));
  }
  return _ReaderEpubFiles(resources, sections);
}
