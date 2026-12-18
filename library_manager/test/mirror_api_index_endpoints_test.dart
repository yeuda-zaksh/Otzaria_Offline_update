import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:library_manager/library_manager.dart';
import 'package:path/path.dart' as p;

/// What Otzaria's reader relies on, one endpoint at a time: each test fails
/// when the writer's rule for it is removed.
void main() {
  const tag = 'v40-20261201064231';
  const slug = MirrorApiIndexWriter.libraryRepositorySlug;
  late Directory root;
  late String mirror;
  final logs = <String>[];

  File drive(String relative) =>
      File(p.joinAll([mirror, ...relative.split('/')]));

  List<int> put(String relative, List<int> bytes) {
    drive(relative)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return bytes;
  }

  void writeLibrary(List<Map<String, Object?>> assets, {String t = tag}) {
    put(
      'library/releases.json',
      utf8.encode(
        jsonEncode({
          'formatVersion': 1,
          'releases': [
            {
              'tag': t,
              'isPrerelease': false,
              'isDraft': false,
              'publishedAt': '2026-12-01T06:42:31.000Z',
              'assets': assets,
            },
          ],
        }),
      ),
    );
  }

  Map<String, Object?> asset(String name, int size, {String? digest}) => {
    'name': name,
    'downloadUrl': 'assets/$tag/$name',
    'size': size,
    'digest': ?digest,
  };

  MirrorApiIndexWriter writer() =>
      MirrorApiIndexWriter(mirrorRoot: mirror, onLog: logs.add);

  Future<void> writeAll() => writer().writeAll();

  List<Map<String, dynamic>> libraryReleases() =>
      (jsonDecode(
                drive(
                  MirrorApiIndexWriter.releasesPathOf(slug),
                ).readAsStringSync(),
              )
              as List)
          .cast<Map<String, dynamic>>();

  Map<String, dynamic> index() =>
      jsonDecode(drive(MirrorApiIndexWriter.indexFileName).readAsStringSync())
          as Map<String, dynamic>;

  List<String> names() => [
    for (final r in libraryReleases())
      for (final a in r['assets'] as List) (a as Map)['name'] as String,
  ];

  setUp(() {
    logs.clear();
    root = Directory.systemTemp.createTempSync('mirror-api-endpoints-');
    mirror = p.join(root.path, 'mirror');
    Directory(mirror).createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  group('digests and sizes', () {
    test(
      'an upper-case digest is written in lower case, with the size',
      () async {
        final bytes = put('library/assets/$tag/a.bin', [1, 2, 3]);
        final hash = sha256.convert(bytes).toString();
        writeLibrary([
          asset('a.bin', 3, digest: 'sha256:${hash.toUpperCase()}'),
        ]);
        await writeAll();

        final entry =
            (libraryReleases().single['assets'] as List).single as Map;
        expect(entry['digest'], 'sha256:$hash');
        expect(entry['size'], 3);
      },
    );

    test(
      'a zero-byte file is not offered, and a short one is not either',
      () async {
        put('library/assets/$tag/zero.bin', []);
        put('library/assets/$tag/short.bin', [1]);
        put('library/assets/$tag/ok.bin', [1, 2]);
        writeLibrary([
          asset('zero.bin', 0),
          asset('short.bin', 2),
          asset('ok.bin', 2),
        ]);
        await writeAll();
        expect(names(), ['ok.bin']);
      },
    );
  });

  group('asset names', () {
    test('names differing only in case are not both listed', () async {
      put('library/assets/$tag/A.bin', [1]);
      put('library/assets/$tag/a.bin', [2]);
      writeLibrary([asset('A.bin', 1), asset('a.bin', 1)]);
      await writeAll();
      expect(names(), ['A.bin']);
      expect(logs.join(), contains('another case'));
    });

    test('a name that is not a plain file name is not listed', () async {
      put('library/assets/$tag/real.bin', [1]);
      writeLibrary([
        for (final name in ['x.', 'a b ', '..', r'a\b', 'c:d'])
          {...asset(name, 1), 'downloadUrl': 'assets/$tag/real.bin'},
        asset('real.bin', 1),
      ]);
      await writeAll();
      expect(names(), ['real.bin']);
    });

    test('a Hebrew name is kept and its URL is percent-encoded', () async {
      put('library/assets/$tag/ספר.bin', [1]);
      writeLibrary([asset('ספר.bin', 1)]);
      await writeAll();
      expect(names(), ['ספר.bin']);
      expect(
        (index()['files'] as Map).keys.single,
        endsWith('/${Uri.encodeComponent('ספר.bin')}'),
      );
    });
  });

  group('links and size limits', () {
    test('an asset that is a symlink is not offered', () async {
      final target = File(p.join(root.path, 'outside.bin'))
        ..writeAsBytesSync([1, 2]);
      Link(p.join(mirror, 'library', 'assets', tag, 'link.bin'))
        ..parent.createSync(recursive: true)
        ..createSync(target.path);
      put('library/assets/$tag/real.bin', [1, 2]);
      writeLibrary([asset('link.bin', 2), asset('real.bin', 2)]);
      await writeAll();
      expect(names(), ['real.bin']);
    }, skip: Platform.isWindows ? 'needs symlink rights' : null);

    test(
      'a releases.json that is too large fails and leaves no index',
      () async {
        put('library/releases.json', List.filled(17 * 1024 * 1024, 0x20));
        await expectLater(writeAll(), throwsA(isA<FileSystemException>()));
        expect(drive(MirrorApiIndexWriter.indexFileName).existsSync(), isFalse);
      },
    );

    test('a releases.json that is a symlink is not read', () async {
      writeLibrary([]);
      final real = File(p.join(root.path, 'real.json'))
        ..writeAsBytesSync(drive('library/releases.json').readAsBytesSync());
      drive('library/releases.json').deleteSync();
      Link(p.join(mirror, 'library', 'releases.json')).createSync(real.path);
      await expectLater(writeAll(), throwsA(isA<FileSystemException>()));
    }, skip: Platform.isWindows ? 'needs symlink rights' : null);

    test(
      'a companions.json that is too large costs only the companions',
      () async {
        put('library/assets/$tag/a.bin', [1]);
        writeLibrary([asset('a.bin', 1)]);
        put('companions/companions.json', List.filled(17 * 1024 * 1024, 0x20));
        await writeAll();
        expect(names(), ['a.bin']);
        expect(index()['source'], isNot(contains('companionsManifest')));
      },
    );

    test('a semantic.json that is too large costs only the vectors', () async {
      put('library/assets/$tag/a.bin', [1]);
      writeLibrary([asset('a.bin', 1)]);
      put('semantic/semantic.json', List.filled(17 * 1024 * 1024, 0x20));
      await writeAll();
      expect([for (final r in libraryReleases()) r['tag_name']], [tag]);
    });
  });

  group('consistency of the files', () {
    test('a repeated run writes the same bytes', () async {
      put('library/assets/$tag/a.bin', [1]);
      writeLibrary([asset('a.bin', 1)]);
      await writeAll();
      final first = drive(MirrorApiIndexWriter.indexFileName).readAsBytesSync();
      final releases = drive(
        MirrorApiIndexWriter.releasesPathOf(slug),
      ).readAsBytesSync();
      await writeAll();
      expect(
        drive(MirrorApiIndexWriter.indexFileName).readAsBytesSync(),
        first,
      );
      expect(
        drive(MirrorApiIndexWriter.releasesPathOf(slug)).readAsBytesSync(),
        releases,
      );
    });

    test('two runs at once leave one valid, current index', () async {
      put('library/assets/$tag/a.bin', [1]);
      writeLibrary([asset('a.bin', 1)]);
      await Future.wait([writeAll(), writeAll()]);
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isTrue);
      expect(index()['repositories'], contains(slug));
      expect(
        Directory(mirror)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.contains('.tmp')),
        isEmpty,
        reason: 'no orphaned temporary file',
      );
    });

    test('the index and every releases.json are UTF-8 without a BOM', () async {
      put('library/assets/$tag/ספר.bin', [1]);
      writeLibrary([asset('ספר.bin', 1)]);
      await writeAll();
      for (final path in [
        MirrorApiIndexWriter.indexFileName,
        MirrorApiIndexWriter.releasesPathOf(slug),
      ]) {
        final bytes = drive(path).readAsBytesSync();
        expect(bytes.take(3), isNot([0xEF, 0xBB, 0xBF]), reason: path);
        expect(() => utf8.decode(bytes), returnsNormally);
      }
    });

    test('a failed run removes the index it replaced', () async {
      put('library/assets/$tag/a.bin', [1]);
      writeLibrary([asset('a.bin', 1)]);
      await writeAll();
      put('library/releases.json', utf8.encode('{broken'));
      await expectLater(writeAll(), throwsA(anything));
      expect(drive(MirrorApiIndexWriter.indexFileName).existsSync(), isFalse);
    });

    test('300 and more releases are all written, newest first', () async {
      final releases = [
        for (var i = 350; i > 0; i--)
          {
            'tag': 'v$i-20260101000000',
            'isPrerelease': false,
            'isDraft': false,
            'publishedAt': '2026-01-01T00:00:00.000Z',
            'assets': <Object?>[],
          },
      ];
      put(
        'library/releases.json',
        utf8.encode(jsonEncode({'formatVersion': 1, 'releases': releases})),
      );
      await writeAll();
      final written = libraryReleases();
      expect(written, hasLength(350));
      expect(written.first['tag_name'], 'v350-20260101000000');
      expect(written.last['tag_name'], 'v1-20260101000000');
    });
  });

  group('ensureMirrorApiIndexCurrent', () {
    LibraryManager manager({bool readOnly = false}) {
      final m = LibraryManager(dataDir: root.path, mirrorReadOnly: readOnly);
      addTearDown(m.dispose);
      return m;
    }

    test('a stale index is rewritten, a current one is left', () async {
      put('library/assets/$tag/a.bin', [1]);
      writeLibrary([asset('a.bin', 1)]);
      await writeAll();
      final m = manager();
      expect(await m.ensureMirrorApiIndexCurrent(), isTrue);

      put('library/assets/$tag/b.bin', [1]);
      writeLibrary([asset('a.bin', 1), asset('b.bin', 1)]);
      expect(await MirrorApiIndexWriter.isCurrent(mirror), isFalse);
      expect(await m.ensureMirrorApiIndexCurrent(), isTrue);
      expect(names(), containsAll(['a.bin', 'b.bin']));
    });

    test('a read-only drive with a stale index stays not current', () async {
      put('library/assets/$tag/a.bin', [1]);
      writeLibrary([asset('a.bin', 1)]);
      await writeAll();
      writeLibrary([]);
      expect(
        await manager(readOnly: true).ensureMirrorApiIndexCurrent(),
        isFalse,
      );
    });

    test('no index and a read-only drive: not current', () async {
      writeLibrary([]);
      expect(
        await manager(readOnly: true).ensureMirrorApiIndexCurrent(),
        isFalse,
      );
    });
  });

  test('a read-only drive is never written', () async {
    put('library/assets/$tag/a.bin', [1]);
    writeLibrary([asset('a.bin', 1)]);
    final manager = LibraryManager(dataDir: root.path, mirrorReadOnly: true);
    addTearDown(manager.dispose);
    await manager.writeMirrorApiIndex();
    expect(drive(MirrorApiIndexWriter.indexFileName).existsSync(), isFalse);
  });
}
