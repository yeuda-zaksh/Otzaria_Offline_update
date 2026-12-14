import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_manager/library_manager.dart';
import 'package:path/path.dart' as p;

/// כונן לדוגמה, נקרא בכללי `LibraryMirror` ו-`SemanticVectorsReleaseLocator` של
/// אוצריא; נשמר ב-[fixtureDir] (`UPDATE_MIRROR_API_FIXTURE=1` כותב אותו מחדש).
void main() {
  const fixtureDir = 'test/fixtures/mirror_api_semantic';
  const tag = 'v40-20261201064231';
  const libraryVersion = 40;
  const manifestName = 'otzaria-vectors-0e87cbd9-v40-base.manifest.json';
  const segmentName = 'otzaria-vectors-0e87cbd9-v40-base.oxv.zst';

  late Directory root;
  late String mirror;

  String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

  File drive(String relative) =>
      File(p.joinAll([mirror, ...relative.split('/')]));

  List<int> put(String relative, List<int> bytes) {
    drive(relative)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return bytes;
  }

  List<int> putJson(String relative, Object json) => put(
    relative,
    utf8.encode('${const JsonEncoder.withIndent('  ').convert(json)}\n'),
  );

  Future<void> buildDrive() async {
    put('library/assets/$tag/seforim.db.zst', utf8.encode('DB'));
    putJson('library/releases.json', {
      'formatVersion': 1,
      'releases': [
        {
          'tag': tag,
          'isPrerelease': false,
          'isDraft': false,
          'publishedAt': '2026-12-01T06:42:31.000Z',
          'assets': [
            {
              'name': 'seforim.db.zst',
              'downloadUrl': 'assets/$tag/seforim.db.zst',
              'size': 2,
            },
          ],
        },
      ],
    });

    final segment = put(
      'semantic/$tag/vectors/$segmentName',
      utf8.encode('SEGMENT'),
    );
    final manifest =
        jsonDecode(File('test/fixtures/qa491.manifest.json').readAsStringSync())
            as Map<String, dynamic>;
    manifest
      ..['toLibraryVersion'] = libraryVersion
      ..['libraryReleaseTag'] = tag
      ..['files'] = [
        {
          'file': segmentName,
          'compression': 'zstd',
          'size': segment.length,
          'sha256': hashOf(segment),
        },
      ];
    final manifestBytes = putJson(
      'semantic/$tag/vectors/$manifestName',
      manifest,
    );
    putJson('semantic/semantic.json', {
      'libraryTag': tag,
      'libraryVersion': libraryVersion,
      'plans': [
        {
          'generation': 'qa491',
          'family': 'legacy',
          'kind': 'base',
          'libraryTag': tag,
          'libraryVersion': libraryVersion,
          'manifestName': manifestName,
          'manifestSize': manifestBytes.length,
          'manifestSha256': hashOf(manifestBytes),
        },
      ],
    });

    final dictionary = put('companions/lexical.db', utf8.encode('DICT'));
    final biographies = put(
      'companions/biographies-app.json.gz',
      utf8.encode('BIO'),
    );
    putJson(
      'companions/companions.json',
      CompanionMirrorManifest(
        exportedAt: DateTime.utc(2026, 12, 1, 7),
        entries: {
          CompanionAsset.dictionary: CompanionMirrorEntry(
            fileName: 'lexical.db',
            size: dictionary.length,
            tag: 'v2026.11.20',
            sha256: hashOf(dictionary),
            assetName: 'lexical-v2.db',
            publishedAt: '2026-11-20T08:00:00Z',
          ),
        },
        biographies: CompanionMirrorEntry(
          fileName: 'biographies-app.json.gz',
          size: biographies.length,
          tag: 'v0.3.0',
          sha256: hashOf(biographies),
          publishedAt: '2026-11-21T07:30:00Z',
        ),
      ).toJson(),
    );
    await MirrorApiIndexWriter(mirrorRoot: mirror).writeAll();
  }

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('mirror-api-contract-');
    mirror = p.join(root.path, 'mirror');
    await buildDrive();
  });
  tearDownAll(() => root.deleteSync(recursive: true));

  Map<String, List<int>> treeOf(String dir) => {
    for (final file in Directory(
      dir,
    ).listSync(recursive: true).whereType<File>())
      p.posix.joinAll(p.split(p.relative(file.path, from: dir))): file
          .readAsBytesSync(),
  };

  test('the drive matches the saved fixture', () {
    final fixture = p.join(fixtureDir, 'mirror');
    if (Platform.environment['UPDATE_MIRROR_API_FIXTURE'] == '1') {
      if (Directory(fixture).existsSync()) {
        Directory(fixture).deleteSync(recursive: true);
      }
      for (final MapEntry(:key, :value) in treeOf(mirror).entries) {
        File(p.joinAll([fixture, ...key.split('/')]))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(value);
      }
    }
    final expected = treeOf(fixture);
    final actual = treeOf(mirror);
    expect(actual.keys.toSet(), expected.keys.toSet());
    for (final MapEntry(:key, :value) in actual.entries) {
      expect(utf8.decode(value), utf8.decode(expected[key]!), reason: key);
    }
  });

  group('read as Otzaria reads it', () {
    late Map<String, dynamic> index;
    late Map<String, ({String path, int size, String? sha256})> files;

    // LibraryMirror.urlKey
    String urlKey(Uri url) => Uri(
      scheme: url.scheme.toLowerCase(),
      host: url.host.toLowerCase(),
      pathSegments: url.pathSegments,
    ).toString();

    // LibraryMirror._resolve
    bool relativeInside(Object? relative) {
      if (relative is! String || relative.isEmpty) return false;
      final segments = relative.split('/');
      return !(p.posix.isAbsolute(relative) ||
          relative.contains(r'\') ||
          relative.contains(':') ||
          segments.any(
            (s) =>
                s.isEmpty ||
                s == '.' ||
                s == '..' ||
                s.endsWith('.') ||
                s.endsWith(' '),
          ));
    }

    setUpAll(() {
      index =
          jsonDecode(
                drive(MirrorApiIndexWriter.indexFileName).readAsStringSync(),
              )
              as Map<String, dynamic>;
      files = {};
      for (final MapEntry(:key, :value)
          in (index['files'] as Map<String, dynamic>).entries) {
        final url = Uri.parse(key);
        final entry = value as Map<String, dynamic>;
        expect(url.hasScheme && url.host.isNotEmpty, isTrue, reason: key);
        expect(relativeInside(entry['path']), isTrue, reason: key);
        expect(entry['size'], isA<int>());
        final sha = entry['sha256'];
        expect(
          sha == null || RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha as String),
          isTrue,
        );
        files[urlKey(url)] = (
          path: entry['path'] as String,
          size: entry['size'] as int,
          sha256: sha as String?,
        );
      }
    });

    test('the index parses: format, repositories, files', () {
      expect(index['formatVersion'], 1);
      final repositories = index['repositories'] as Map<String, dynamic>;
      for (final MapEntry(:key, :value) in repositories.entries) {
        expect(key.split('/'), hasLength(2));
        expect(relativeInside((value as Map)['releases']), isTrue);
        expect(value['latest'], anyOf(isNull, isA<String>()));
      }
    });

    /// `GET .../repos/<slug>/releases` → the list, as LibraryMirrorHttpClient
    /// serves it.
    List<Map<String, dynamic>> releasesOf(String slug) {
      final repo = (index['repositories'] as Map<String, dynamic>)[slug] as Map;
      return (jsonDecode(drive(repo['releases'] as String).readAsStringSync())
              as List)
          .cast<Map<String, dynamic>>();
    }

    ({File file, int size, String? sha256}) download(String url) {
      final entry = files[urlKey(Uri.parse(url))];
      expect(entry, isNotNull, reason: 'no drive file for $url');
      final file = drive(entry!.path);
      expect(file.lengthSync(), entry.size, reason: url);
      return (file: file, size: entry.size, sha256: entry.sha256);
    }

    String? digestOf(Map<String, dynamic> asset) => switch (asset['digest']) {
      final String d when d.startsWith('sha256:') =>
        d.substring(7).toLowerCase(),
      _ => null,
    };

    test('SemanticVectorsReleaseLocator finds and verifies the base', () {
      final releases = releasesOf(MirrorApiIndexWriter.libraryRepositorySlug);
      // libraryTagFor: the first `^v(\d+)-` tag of the version.
      final libraryTag = releases
          .map((r) => r['tag_name'] as String)
          .firstWhere(
            (t) => RegExp(r'^v(\d+)-').firstMatch(t)?.group(1) == '40',
          );
      expect(libraryTag, tag);

      // releases/tags/<anchor prefix><library tag>
      final release = releases.singleWhere(
        (r) => r['tag_name'] == 'vectors-qa491-$libraryTag',
      );
      final assets = {
        for (final a
            in (release['assets'] as List).cast<Map<String, dynamic>>())
          a['name'] as String: a,
      };
      final manifestAsset = assets.values.singleWhere(
        (a) =>
            (a['name'] as String).startsWith('otzaria-vectors-') &&
            (a['name'] as String).endsWith('-base.manifest.json'),
      );
      final manifestBytes = download(
        manifestAsset['browser_download_url'] as String,
      ).file.readAsBytesSync();
      expect(digestOf(manifestAsset), hashOf(manifestBytes));

      final manifest = jsonDecode(utf8.decode(manifestBytes)) as Map;
      expect(manifest['kind'], 'base');
      expect(manifest['toLibraryVersion'], libraryVersion);
      expect(manifest['libraryReleaseTag'], libraryTag);
      for (final entry in (manifest['files'] as List).cast<Map>()) {
        final name = entry['file'] as String;
        // _isPlainFileName
        expect(p.basename(name), name);
        expect(name.contains(RegExp(r'[/\\:\x00]')), isFalse);
        final asset = assets[name]!;
        final file = download(asset['browser_download_url'] as String);
        // A single segment is read straight from the drive and checked.
        expect(file.size, entry['size']);
        expect(hashOf(file.file.readAsBytesSync()), entry['sha256']);
        expect(digestOf(asset), entry['sha256']);
        expect(file.file.path.endsWith('.zst'), name.endsWith('.zst'));
      }
    });

    test('the library stays latest; vectors are not a library release', () {
      final repo =
          (index['repositories'] as Map<String, dynamic>)[MirrorApiIndexWriter
                  .libraryRepositorySlug]
              as Map;
      expect(repo['latest'], tag);
    });

    test('dictionary and biographies: digest, name and date', () {
      final dictionary = releasesOf(
        MirrorApiIndexWriter.dictionaryRepositorySlug,
      ).single;
      // MagicDictionaryDownloader: the first of lexical-v2.db, lexical.db.
      final asset = (dictionary['assets'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere(
            (a) => (a['browser_download_url'] as String).endsWith(
              '/lexical-v2.db',
            ),
          );
      expect(
        digestOf(asset),
        hashOf(
          download(
            asset['browser_download_url'] as String,
          ).file.readAsBytesSync(),
        ),
      );
      expect(dictionary['published_at'], '2026-11-20T08:00:00.000Z');

      final bio = releasesOf(
        MirrorApiIndexWriter.biographiesRepositorySlug,
      ).single;
      final bioAsset = (bio['assets'] as List).single as Map<String, dynamic>;
      expect(digestOf(bioAsset), hashOf(utf8.encode('BIO')));
      expect(bio['published_at'], '2026-11-21T07:30:00.000Z');
    });
  });
}
