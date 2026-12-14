import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_manager/library_manager.dart';
import 'package:library_manager/src/services/semantic_search_assets.dart'
    show SemanticSearchAssets;
import 'package:path/path.dart' as p;
import 'package:seforim_library_updater/seforim_library_updater.dart';

/// החיפוש החכם בתיאור ה-API של המראה: release וקטורים בתוך רשימת
/// SeforimLibrary, קובצי המודל כמפתחות files, ומה שאוצריא קוראת מהם.
void main() {
  const tag = 'v40-20261201064231';
  const older = 'v39-20261115101010';
  const librarySlug = 'Otzaria/SeforimLibrary';
  const anchorTag = 'vectors-qa491-$tag';
  const manifestName = 'otzaria-vectors-0e87cbd9-v40-base.manifest.json';
  const segmentName = 'otzaria-vectors-0e87cbd9-v40-base.oxv.zst';
  const model = SemanticModelSpec.qa491;

  late Directory root;
  late String mirror;
  final logs = <String>[];

  String hashOf(List<int> bytes) => sha256.convert(bytes).toString();

  File drive(String relative) =>
      File(p.joinAll([mirror, ...relative.split('/')]));

  List<int> put(String relative, List<int> bytes) {
    drive(relative)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return bytes;
  }

  void writeLibrary(List<String> tags, {Set<String> prereleases = const {}}) {
    final releases = [
      for (final (i, t) in tags.indexed)
        {
          'tag': t,
          'isPrerelease': prereleases.contains(t),
          'isDraft': false,
          'publishedAt': '2026-12-0${i + 1}T06:42:31.000Z',
          'assets': [
            {
              'name': 'seforim.db.zst',
              'downloadUrl': 'assets/$t/seforim.db.zst',
              'size': 2,
            },
          ],
        },
    ];
    for (final t in tags) {
      put('library/assets/$t/seforim.db.zst', [1, 2]);
    }
    put(
      'library/releases.json',
      utf8.encode(jsonEncode({'formatVersion': 1, 'releases': releases})),
    );
  }

  /// מניפסט אמיתי (fixture) שהוסב לתג [tag] ולקבצים קטנים.
  ({String name, int size, String sha}) putVectors({
    String folderTag = tag,
    String name = manifestName,
    List<Map<String, Object?>>? files,
  }) {
    final segment = put(
      'semantic/$folderTag/vectors/$segmentName',
      utf8.encode('SEGMENT'),
    );
    final manifest =
        jsonDecode(File('test/fixtures/qa491.manifest.json').readAsStringSync())
            as Map<String, dynamic>;
    manifest
      ..['toLibraryVersion'] = 40
      ..['libraryReleaseTag'] = tag
      ..['files'] =
          files ??
          [
            {
              'file': segmentName,
              'compression': 'zstd',
              'size': segment.length,
              'sha256': hashOf(segment),
            },
          ];
    final bytes = put(
      'semantic/$folderTag/vectors/$name',
      utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
    );
    return (name: name, size: bytes.length, sha: hashOf(bytes));
  }

  void putModel({String folderTag = tag, Set<String> skip = const {}}) {
    for (final file in [...model.files, SemanticSearchAssets.tokenizerZip]) {
      if (skip.contains(file.name)) continue;
      final target = drive('semantic/$folderTag/${model.folder}/${file.name}')
        ..parent.createSync(recursive: true);
      // The writer checks sizes only; a sparse file keeps the test light.
      target.openSync(mode: FileMode.write)
        ..truncateSync(file.size)
        ..closeSync();
    }
  }

  void writeSemanticJson(List<Map<String, Object?>> plans) => put(
    'semantic/semantic.json',
    utf8.encode(
      jsonEncode({'libraryTag': tag, 'libraryVersion': 40, 'plans': plans}),
    ),
  );

  Map<String, Object?> anchorPlan(({String name, int size, String sha}) m) => {
    'generation': 'qa491',
    'family': 'legacy',
    'kind': 'base',
    'libraryTag': tag,
    'libraryVersion': 40,
    'manifestName': m.name,
    'manifestSize': m.size,
    'manifestSha256': m.sha,
  };

  void fullDrive() {
    writeLibrary([tag, older]);
    writeSemanticJson([anchorPlan(putVectors())]);
    putModel();
  }

  Future<void> writeAll() =>
      MirrorApiIndexWriter(mirrorRoot: mirror, onLog: logs.add).writeAll();

  Map<String, dynamic> readIndex() =>
      jsonDecode(drive(MirrorApiIndexWriter.indexFileName).readAsStringSync())
          as Map<String, dynamic>;

  List<Map<String, dynamic>> libraryReleases() =>
      (jsonDecode(
                drive(
                  MirrorApiIndexWriter.releasesPathOf(librarySlug),
                ).readAsStringSync(),
              )
              as List)
          .cast<Map<String, dynamic>>();

  Map<String, dynamic> releaseOf(String t) =>
      libraryReleases().singleWhere((r) => r['tag_name'] == t);

  Map<String, dynamic> filesOf() =>
      readIndex()['files'] as Map<String, dynamic>;

  String downloadUrl(String t, String name) =>
      'https://github.com/$librarySlug/releases/download/$t/$name';

  setUp(() {
    logs.clear();
    root = Directory.systemTemp.createTempSync('mirror-api-semantic-');
    mirror = p.join(root.path, 'mirror');
    Directory(mirror).createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('vectors join SeforimLibrary, right after their library', () async {
    fullDrive();
    await writeAll();

    final index = readIndex();
    final repositories = index['repositories'] as Map<String, dynamic>;
    expect(
      repositories.keys.where((k) => k.toLowerCase().contains('vector')),
      isEmpty,
    );
    expect(repositories[librarySlug], {
      'releases': MirrorApiIndexWriter.releasesPathOf(librarySlug),
      'latest': tag,
    });
    expect(
      [for (final r in libraryReleases()) r['tag_name']],
      [tag, anchorTag, older],
    );

    final release = releaseOf(anchorTag);
    expect(release['draft'], isFalse);
    expect(release['prerelease'], isFalse);
    final assets = (release['assets'] as List).cast<Map<String, dynamic>>();
    expect([for (final a in assets) a['name']], [manifestName, segmentName]);
    for (final asset in assets) {
      final name = asset['name'] as String;
      final bytes = drive('semantic/$tag/vectors/$name').readAsBytesSync();
      expect(asset['digest'], 'sha256:${hashOf(bytes)}');
      expect(asset['size'], bytes.length);
      expect(asset['state'], 'uploaded');
      expect(asset['browser_download_url'], downloadUrl(anchorTag, name));
      expect(filesOf()[downloadUrl(anchorTag, name)], {
        'path': 'semantic/$tag/vectors/$name',
        'size': bytes.length,
        'sha256': hashOf(bytes),
      });
    }
    expect(index['source'], contains(MirrorApiIndexWriter.semanticSourceKey));
  });

  test(
    'model files are URL-only keys in the drive copy, with hashes',
    () async {
      fullDrive();
      await writeAll();

      final files = filesOf();
      for (final file in [...model.files, SemanticSearchAssets.tokenizerZip]) {
        expect(files['${model.baseUrl}/${file.name}'], {
          'path': 'semantic/$tag/${model.folder}/${file.name}',
          'size': file.size,
          'sha256': file.sha256,
        }, reason: file.name);
      }
      expect(
        libraryReleases()
            .expand((r) => r['assets'] as List)
            .map((a) => (a as Map)['name']),
        isNot(contains('model.json')),
      );
    },
  );

  test('a missing or truncated model file is not listed', () async {
    writeLibrary([tag]);
    writeSemanticJson([anchorPlan(putVectors())]);
    putModel(skip: {'LICENSE'});
    drive('semantic/$tag/${model.folder}/model.json').writeAsStringSync('{}');
    await writeAll();

    final files = filesOf();
    expect(files, isNot(contains('${model.baseUrl}/LICENSE')));
    expect(files, isNot(contains('${model.baseUrl}/model.json')));
    expect(files, contains('${model.baseUrl}/query.int8.onnx'));
    expect(releaseOf(anchorTag), isNotNull);
  });

  test('windows base: its own tag; a chain is left out', () async {
    writeLibrary([tag]);
    final anchor = putVectors();
    const windowsName = 'otzaria-vectors-1111-v40-base.manifest.json';
    final windows = putVectors(name: windowsName);
    writeSemanticJson([
      anchorPlan(anchor),
      {
        'generation': 'qa491',
        'family': 'windows',
        'kind': 'base',
        'libraryTag': tag,
        'libraryVersion': 40,
        'identityDigest': 'a' * 64,
        'base': {
          'name': windows.name,
          'size': windows.size,
          'sha256': windows.sha,
        },
        'steps': <Object>[],
      },
    ]);
    await writeAll();
    expect(
      [for (final r in libraryReleases()) r['tag_name']],
      [tag, anchorTag, 'vectors-qa491-windows-$tag'],
    );

    writeSemanticJson([
      {
        'generation': 'qa491',
        'family': 'windows',
        'kind': 'chain',
        'libraryTag': tag,
        'libraryVersion': 40,
        'identityDigest': 'a' * 64,
        'base': {
          'name': windows.name,
          'size': windows.size,
          'sha256': windows.sha,
        },
        'steps': [
          {
            'releaseTag': 'vectors-qa491-windows-delta-$tag',
            'libraryTag': tag,
            'from': 39,
            'to': 40,
            'name': 'otzaria-vectors-1111-v39-v40.manifest.json',
            'size': 10,
            'sha256': 'b' * 64,
          },
        ],
      },
    ]);
    await writeAll();
    expect([for (final r in libraryReleases()) r['tag_name']], [tag]);
  });

  test('a prerelease library makes its vectors a prerelease too', () async {
    writeLibrary([tag, older], prereleases: {tag});
    writeSemanticJson([anchorPlan(putVectors())]);
    await writeAll();
    expect(releaseOf(anchorTag)['prerelease'], isTrue);
    // LibraryMirrorHttpClient._latest: the recorded tag, else the first stable.
    final latest = (readIndex()['repositories'] as Map)[librarySlug]['latest'];
    expect(latest, older);
    expect(
      libraryReleases().firstWhere((r) => r['prerelease'] != true)['tag_name'],
      older,
    );
  });

  group('a set that Otzaria could not install is left out whole', () {
    Future<void> expectDropped(String why) async {
      await writeAll();
      expect([for (final r in libraryReleases()) r['tag_name']], [tag]);
      expect(filesOf().keys.where((k) => k.contains(anchorTag)), isEmpty);
      expect(logs.join('\n'), contains(why));
    }

    test('a manifest that does not match semantic.json', () async {
      writeLibrary([tag]);
      final m = putVectors();
      writeSemanticJson([
        anchorPlan((name: m.name, size: m.size, sha: 'c' * 64)),
      ]);
      await expectDropped('does not match semantic.json');
    });

    test('a missing or truncated segment', () async {
      writeLibrary([tag]);
      writeSemanticJson([anchorPlan(putVectors())]);
      drive('semantic/$tag/vectors/$segmentName').writeAsStringSync('SEG');
      await expectDropped('missing or not 7 bytes');
    });

    for (final unsafe in [
      '../x.zst',
      r'a\b.zst',
      'a/b.zst',
      'c:x',
      '.hidden',
    ]) {
      test('an unsafe segment name "$unsafe"', () async {
        writeLibrary([tag]);
        writeSemanticJson([
          anchorPlan(
            putVectors(
              files: [
                {'file': unsafe, 'size': 1, 'sha256': 'd' * 64},
              ],
            ),
          ),
        ]);
        await expectDropped('unusable manifest entry');
      });
    }

    test('a name listed twice, or a missing hash', () async {
      writeLibrary([tag]);
      final segment = {'file': segmentName, 'size': 7, 'sha256': 'e' * 64};
      writeSemanticJson([
        anchorPlan(putVectors(files: [segment, segment])),
      ]);
      await expectDropped('unusable manifest entry');

      logs.clear();
      writeSemanticJson([
        anchorPlan(
          putVectors(
            files: [
              {'file': segmentName, 'size': 7},
            ],
          ),
        ),
      ]);
      await expectDropped('unusable manifest entry');
    });

    test(
      'an unsafe manifest name in semantic.json (its parser drops it)',
      () async {
        writeLibrary([tag]);
        final m = putVectors();
        writeSemanticJson([
          anchorPlan((name: '../$manifestName', size: m.size, sha: m.sha)),
        ]);
        await expectDropped('');
      },
    );

    test('a library tag Windows would trim', () async {
      const unsafe = 'v40-x.';
      writeLibrary([tag]);
      final m = putVectors();
      put(
        'semantic/semantic.json',
        utf8.encode(
          jsonEncode({
            'libraryTag': unsafe,
            'libraryVersion': 40,
            'plans': [
              {...anchorPlan(m), 'libraryTag': unsafe},
            ],
          }),
        ),
      );
      await expectDropped('unsafe file name');
    });

    test('its library release is not on the drive', () async {
      writeLibrary([older]);
      writeSemanticJson([anchorPlan(putVectors())]);
      await writeAll();
      expect([for (final r in libraryReleases()) r['tag_name']], [older]);
      expect(logs.join('\n'), contains('library release $tag not listed'));
    });
  });

  test('a corrupt semantic.json costs only the vectors', () async {
    writeLibrary([tag]);
    putVectors();
    put('semantic/semantic.json', utf8.encode('{not json'));
    await writeAll();
    expect([for (final r in libraryReleases()) r['tag_name']], [tag]);
    expect(
      await MirrorApiIndexWriter.isCurrent(mirror),
      isTrue,
      reason: 'the fingerprint is of the file as it is',
    );
  });

  group('isCurrent', () {
    test('follows semantic.json', () async {
      fullDrive();
      await writeAll();
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isTrue);

      final json = drive('semantic/semantic.json');
      json.writeAsStringSync('${json.readAsStringSync()} ');
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isFalse);

      await writeAll();
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isTrue);
      json.deleteSync();
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isFalse);
    });

    test('an index from before the vectors is stale once they come', () async {
      writeLibrary([tag]);
      await writeAll();
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isTrue);
      writeSemanticJson([anchorPlan(putVectors())]);
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isFalse);
    });
  });

  test('the offline library discovery ignores the vectors releases', () async {
    fullDrive();
    await writeAll();
    final all = [for (final r in libraryReleases()) LibraryRelease.fromJson(r)];
    final vectors = all.where((r) => r.tag.startsWith('vectors-')).toList();
    expect(vectors, hasLength(1));
    for (final release in vectors) {
      expect(release.deltaManifestAssets, isEmpty);
      expect(release.fullDbAssetFor(maxSchemaVersion: 99), isNull);
      expect(release.unsupportedFullDbSchemaFor(maxSchemaVersion: 0), isNull);
    }
    final withVectors = OfflineLibraryUpdateDiscovery.latestOnlineRelease(
      all,
      allowPrerelease: false,
      supportedDbSchemaVersion: kSupportedDbSchemaVersion,
    );
    final without = OfflineLibraryUpdateDiscovery.latestOnlineRelease(
      all.where((r) => !vectors.contains(r)).toList(),
      allowPrerelease: false,
      supportedDbSchemaVersion: kSupportedDbSchemaVersion,
    );
    expect(withVectors?.tag, tag);
    expect(withVectors?.tag, without?.tag);
    expect(withVectors?.version, without?.version);
  });

  group('companion releases keep digest and published_at', () {
    void writeCompanions({String? assetName, String? publishedAt}) {
      List<int> file(String name, String content) =>
          put('companions/$name', utf8.encode(content));
      final dict = file('lexical.db', 'DICT');
      final bio = file('biographies-app.json.gz', 'BIO');
      put(
        'companions/companions.json',
        utf8.encode(
          jsonEncode(
            CompanionMirrorManifest(
              entries: {
                CompanionAsset.dictionary: CompanionMirrorEntry(
                  fileName: 'lexical.db',
                  size: dict.length,
                  tag: 'dict-v7',
                  sha256: hashOf(dict),
                  assetName: assetName,
                  publishedAt: publishedAt,
                ),
              },
              biographies: CompanionMirrorEntry(
                fileName: 'biographies-app.json.gz',
                size: bio.length,
                tag: 'v0.3.0',
                sha256: hashOf(bio),
                publishedAt: publishedAt,
              ),
            ).toJson(),
          ),
        ),
      );
    }

    Map<String, dynamic> releaseIn(String slug) =>
        (jsonDecode(
                  drive(
                    MirrorApiIndexWriter.releasesPathOf(slug),
                  ).readAsStringSync(),
                )
                as List)
            .cast<Map<String, dynamic>>()
            .single;

    for (final (recorded, served) in [
      ('lexical-v2.db', 'lexical-v2.db'),
      ('lexical.db', 'lexical.db'),
      (null, 'lexical.db'),
      ('other.db', 'lexical.db'),
    ]) {
      test('dictionary recorded as $recorded is served as $served', () async {
        writeLibrary([tag]);
        writeCompanions(
          assetName: recorded,
          publishedAt: '2026-11-20T08:00:00Z',
        );
        await writeAll();

        final dictionary = releaseIn(
          MirrorApiIndexWriter.dictionaryRepositorySlug,
        );
        final asset = (dictionary['assets'] as List).single as Map;
        expect(asset['name'], served);
        expect(asset['digest'], 'sha256:${hashOf(utf8.encode('DICT'))}');
        expect(dictionary['published_at'], '2026-11-20T08:00:00.000Z');
        expect(filesOf()[asset['browser_download_url']], {
          'path': 'companions/lexical.db',
          'size': 4,
          'sha256': hashOf(utf8.encode('DICT')),
        });
      });
    }

    test('biographies: digest and published_at; none without a date', () async {
      writeLibrary([tag]);
      writeCompanions(publishedAt: '2026-11-21T09:30:00+02:00');
      await writeAll();
      final bio = releaseIn(MirrorApiIndexWriter.biographiesRepositorySlug);
      expect(bio['published_at'], '2026-11-21T07:30:00.000Z');
      expect(bio['created_at'], bio['published_at']);
      expect(
        ((bio['assets'] as List).single as Map)['digest'],
        'sha256:${hashOf(utf8.encode('BIO'))}',
      );

      writeCompanions();
      await writeAll();
      expect(
        releaseIn(MirrorApiIndexWriter.biographiesRepositorySlug),
        isNot(contains('published_at')),
      );
    });

    test('the new companions.json fields survive a round trip', () {
      const entry = CompanionMirrorEntry(
        fileName: 'lexical.db',
        size: 1,
        assetName: 'lexical-v2.db',
        publishedAt: '2026-11-20T08:00:00Z',
      );
      final back = CompanionMirrorEntry.fromJson(entry.toJson());
      expect(back.assetName, 'lexical-v2.db');
      expect(back.publishedAt, '2026-11-20T08:00:00Z');
      expect(
        const CompanionMirrorEntry(fileName: 'a', size: 1).toJson(),
        isNot(anyOf(contains('assetName'), contains('publishedAt'))),
      );
    });
  });
}
