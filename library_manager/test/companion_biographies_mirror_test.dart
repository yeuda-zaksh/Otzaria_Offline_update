import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:library_manager/library_manager.dart';
import 'package:path/path.dart' as p;

/// הביוגרפיות וקובץ הקישורים של המחברים: נסעו במראה כדי שאוצריא תקרא אותם
/// מהכונן; המתקין כאן אינו נוגע בהם.
void main() {
  late Directory tempDir;
  late String destDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('companions-bio-');
    destDir = p.join(tempDir.path, 'companions');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  const validLinks = '{"version":1,"authors":{"author":"id1"}}';

  Uint8List bodyOf(String name, [String revision = '']) =>
      Uint8List.fromList(utf8.encode('payload:$name$revision'));

  Map<String, dynamic> assetJson(String name, String url, String revision) => {
    'name': name,
    'browser_download_url': url,
    'size': bodyOf(name, revision).length,
    'id': name.hashCode.abs(),
    'updated_at': '2026-08-01T00:00:00Z',
    'digest': 'sha256:${sha256.convert(bodyOf(name, revision))}',
  };

  ({CompanionAssetsMirror mirror, Map<String, int> hits}) build({
    String bioTag = 'v0.3.0',
    String bioRevision = '',
    bool bioAsset = true,
    bool bioApiDown = false,
    String linksBody = validLinks,
    int linksStatus = 200,
  }) {
    final hits = <String, int>{};
    final client = MockClient.streaming((request, _) async {
      final url = request.url.toString();
      hits[url] = (hits[url] ?? 0) + 1;
      Uint8List body;
      if (url.contains('/repos/Otzaria/toldot-gedolei-yisrael/')) {
        if (bioApiDown) return http.StreamedResponse(const Stream.empty(), 403);
        body = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tag_name': bioTag,
              'assets': [
                if (bioAsset)
                  assetJson(
                    'biographies-app.json.gz',
                    'https://x/dl/biographies-app.json.gz',
                    bioRevision,
                  ),
              ],
            }),
          ),
        );
      } else if (url.startsWith('https://raw.githubusercontent.com/')) {
        body = Uint8List.fromList(utf8.encode(linksBody));
        return http.StreamedResponse(
          Stream.value(body),
          linksStatus,
          contentLength: body.length,
        );
      } else if (url.contains('/repos/Otzaria/otzaria-library/')) {
        body = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tag_name': 'lib-v9',
              'assets': [
                assetJson(
                  'talmud_bavli_latest.tar.zst',
                  'https://x/talmud_bavli_latest.tar.zst',
                  '',
                ),
              ],
            }),
          ),
        );
      } else if (url.contains('/repos/Otzaria/otzar-HB_catalog/')) {
        body = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tag_name': 'cat-v3',
              'assets': [
                assetJson(
                  'otzar-HB_catalog.db.zst',
                  'https://x/otzar-HB_catalog.db.zst',
                  '',
                ),
                assetJson('version.txt', 'https://x/version.txt', ''),
              ],
            }),
          ),
        );
      } else if (url.contains('/repos/Otzaria/SeforimMagicIndexer/')) {
        body = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tag_name': 'dict-v7',
              'assets': [assetJson('lexical.db', 'https://x/lexical.db', '')],
            }),
          ),
        );
      } else {
        final name = url.split('/').last;
        body = name == 'version.txt'
            ? Uint8List.fromList(utf8.encode('55'))
            : bodyOf(
                name,
                name == 'biographies-app.json.gz' ? bioRevision : '',
              );
      }
      return http.StreamedResponse(
        Stream.value(body),
        200,
        contentLength: body.length,
      );
    });
    return (mirror: CompanionAssetsMirror(httpClient: client), hits: hits);
  }

  const bioUrl = 'https://x/dl/biographies-app.json.gz';
  const linksUrl = CompanionAssetsMirror.authorLinksUrl;

  test(
    'the release asset and the author links land in companions.json',
    () async {
      final built = build();
      addTearDown(built.mirror.dispose);

      final manifest = await built.mirror.sync(destDir: destDir);

      final bio = manifest.biographies!;
      expect(bio.fileName, 'biographies-app.json.gz');
      expect(bio.tag, 'v0.3.0');
      expect(bio.size, bodyOf('biographies-app.json.gz').length);
      expect(
        bio.sha256,
        sha256.convert(bodyOf('biographies-app.json.gz')).toString(),
      );
      expect(
        File(p.join(destDir, bio.fileName)).readAsBytesSync(),
        bodyOf('biographies-app.json.gz'),
      );
      final links = manifest.authorLinks!;
      expect(links.fileName, 'author_biographies.json');
      expect(links.sha256, sha256.convert(utf8.encode(validLinks)).toString());
      expect(
        File(p.join(destDir, links.fileName)).readAsStringSync(),
        validLinks,
      );

      final reloaded = (await CompanionMirrorManifest.load(destDir))!;
      expect(reloaded.biographies!.tag, 'v0.3.0');
      expect(reloaded.authorLinks!.size, utf8.encode(validLinks).length);
      expect(reloaded.entries.keys, containsAll(CompanionAsset.values));
    },
  );

  test('a bytes-identical second run neither refetches nor rewrites', () async {
    final first = build();
    addTearDown(first.mirror.dispose);
    await first.mirror.sync(destDir: destDir);
    final linksFile = File(p.join(destDir, 'author_biographies.json'));
    final stamp = linksFile.lastModifiedSync();

    final second = build();
    addTearDown(second.mirror.dispose);
    await second.mirror.sync(destDir: destDir);

    expect(second.hits[bioUrl], isNull, reason: 'a complete asset is skipped');
    expect(second.hits[linksUrl], 1);
    expect(linksFile.lastModifiedSync(), stamp);
  });

  test('a new biographies release replaces the asset and the entry', () async {
    final first = build();
    addTearDown(first.mirror.dispose);
    await first.mirror.sync(destDir: destDir);

    final second = build(bioTag: 'v0.4.0', bioRevision: ':v4');
    addTearDown(second.mirror.dispose);
    final manifest = await second.mirror.sync(destDir: destDir);

    expect(manifest.biographies!.tag, 'v0.4.0');
    expect(
      File(p.join(destDir, 'biographies-app.json.gz')).readAsBytesSync(),
      bodyOf('biographies-app.json.gz', ':v4'),
    );
  });

  test('a missing asset or a down API never fails the others', () async {
    final warnings = <String>[];
    final built = build(bioAsset: false);
    addTearDown(built.mirror.dispose);

    final manifest = await built.mirror.sync(
      destDir: destDir,
      onWarning: (name, _) => warnings.add(name),
    );

    expect(manifest.biographies, isNull);
    expect(manifest.authorLinks, isNotNull);
    expect(manifest.entries.keys, containsAll(CompanionAsset.values));
    expect(warnings, hasLength(1));
  });

  test('a failed refresh keeps the complete previous files listed', () async {
    final first = build();
    addTearDown(first.mirror.dispose);
    await first.mirror.sync(destDir: destDir);

    final second = build(bioApiDown: true, linksStatus: 500);
    addTearDown(second.mirror.dispose);
    final warnings = <String>[];
    final manifest = await second.mirror.sync(
      destDir: destDir,
      onWarning: (name, _) => warnings.add(name),
    );

    expect(warnings, hasLength(2));
    expect(manifest.biographies!.tag, 'v0.3.0');
    expect(manifest.authorLinks!.fileName, 'author_biographies.json');
  });

  test('links Otzaria would reject are never written', () async {
    for (final bad in [
      '{"version":2,"authors":{}}',
      '{"version":1}',
      '{"version":1,"authors":{" a":"b"}}',
      '{"version":1,"authors":{"a":""}}',
      '{"version":1,"authors":{"a":5}}',
      'not json',
    ]) {
      final built = build(linksBody: bad);
      addTearDown(built.mirror.dispose);
      final warnings = <String>[];
      final manifest = await built.mirror.sync(
        destDir: destDir,
        onWarning: (name, _) => warnings.add(name),
      );
      expect(manifest.authorLinks, isNull, reason: bad);
      expect(
        File(p.join(destDir, 'author_biographies.json')).existsSync(),
        isFalse,
        reason: bad,
      );
      expect(warnings, hasLength(1), reason: bad);
    }
  });

  test('changed links content replaces the file atomically', () async {
    final first = build();
    addTearDown(first.mirror.dispose);
    await first.mirror.sync(destDir: destDir);

    const next = '{"version":1,"authors":{"author":"id2"}}';
    final second = build(linksBody: next);
    addTearDown(second.mirror.dispose);
    final manifest = await second.mirror.sync(destDir: destDir);

    expect(
      File(p.join(destDir, 'author_biographies.json')).readAsStringSync(),
      next,
    );
    expect(
      manifest.authorLinks!.sha256,
      sha256.convert(utf8.encode(next)).toString(),
    );
    expect(
      Directory(destDir).listSync().map((e) => p.basename(e.path)),
      isNot(contains(endsWith('.tmp'))),
    );
  });

  test(
    'peekPending ignores the biographies: it never triggers a download',
    () async {
      final first = build();
      addTearDown(first.mirror.dispose);
      await first.mirror.sync(destDir: destDir);

      final second = build(bioTag: 'v9.9.9', bioRevision: ':new');
      addTearDown(second.mirror.dispose);
      expect(await second.mirror.peekPending(destDir: destDir), isEmpty);
      expect(second.hits.keys.where((u) => u.contains('toldot')), isEmpty);
    },
  );

  group('companions.json compatibility', () {
    test('an old file without the new keys still loads', () async {
      Directory(destDir).createSync(recursive: true);
      File(p.join(destDir, 'companions.json')).writeAsStringSync(
        jsonEncode({
          'formatVersion': 1,
          'exportedAt': '2026-01-01T00:00:00.000',
          'talmud': {'fileName': 't.tar.zst', 'size': 3, 'tag': 'x'},
        }),
      );

      final manifest = (await CompanionMirrorManifest.load(destDir))!;

      expect(manifest.entries.keys, [CompanionAsset.talmud]);
      expect(manifest.biographies, isNull);
      expect(manifest.authorLinks, isNull);
      expect(manifest.isEmpty, isFalse);
      expect(manifest.allEntries.map((e) => e.fileName), ['t.tar.zst']);
    });

    test('a reader that only knows the three assets ignores the rest', () {
      const manifest = CompanionMirrorManifest(
        entries: {
          CompanionAsset.dictionary: CompanionMirrorEntry(
            fileName: 'lexical.db',
            size: 1,
          ),
        },
        biographies: CompanionMirrorEntry(
          fileName: 'biographies-app.json.gz',
          size: 2,
          tag: 'v1',
        ),
        authorLinks: CompanionMirrorEntry(
          fileName: 'author_biographies.json',
          size: 3,
        ),
      );
      final json = manifest.toJson();

      // The loop an older launcher runs: only the enum's names are read.
      for (final asset in CompanionAsset.values) {
        expect(
          json.containsKey(asset.name),
          asset == CompanionAsset.dictionary,
        );
      }
      final reloaded = CompanionMirrorManifest.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(reloaded.entries.keys, [CompanionAsset.dictionary]);
      expect(reloaded.biographies!.fileName, 'biographies-app.json.gz');
      expect(reloaded.authorLinks!.size, 3);
      expect(reloaded.allEntries, hasLength(3));
    });

    test('a manifest holding only the extras is empty for the installer', () {
      const manifest = CompanionMirrorManifest(
        entries: {},
        biographies: CompanionMirrorEntry(fileName: 'b', size: 1),
      );
      expect(manifest.isEmpty, isTrue);
      expect(manifest.allEntries, hasLength(1));
    });
  });
}
