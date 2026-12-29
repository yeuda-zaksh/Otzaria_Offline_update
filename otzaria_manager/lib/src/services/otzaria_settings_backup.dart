import 'dart:io';

import 'package:path/path.dart' as p;

/// עותק של נתוני המשתמש של אוצריא לפני "איפוס הגדרות" של המתקין. היעד תחת
/// `backups`, שהאיפוס משאיר במקומו.
class OtzariaSettingsBackup {
  const OtzariaSettingsBackup._();

  /// בכל עומק, כי המתקין משאיר אותן בכל עומק.
  static const Set<String> _keptByReset = {'books', 'backups'};

  /// בשורש בלבד: אינדקסים ומטמונים שנבנים מחדש.
  static const Set<String> _skippedAtRoot = {
    'index',
    'vectors',
    'library_release_cache',
    'library_update_cache',
    'semantic-import',
    'logs',
  };

  /// ב-`webview2` יושבים נתוני התוספים; רק המטמונים שם מדולגים.
  static const Set<String> _browserCaches = {
    'cache',
    'code cache',
    'gpucache',
    'grshadercache',
    'shadercache',
  };

  /// התיקיות שהאיפוס ב-`otzaria.iss` מרוקן, לפי שם תיקיית הגיבוי.
  static Map<String, String> _sources(Map<String, String> environment) {
    final roaming = environment['APPDATA'];
    final local = environment['LOCALAPPDATA'];
    final common = environment['ProgramData'];
    return {
      if (roaming != null) 'roaming': p.join(roaming, 'otzaria'),
      if (common != null) 'common': p.join(common, 'otzaria'),
      if (local != null) 'local': p.join(local, 'otzaria'),
      if (roaming != null) 'example': p.join(roaming, 'com.example', 'otzaria'),
      if (local != null) 'legacy': p.join(local, 'אוצריא'),
    };
  }

  /// מחזיר את תיקיית הגיבוי, או `null` כשאין מה לגבות. כשל נזרק: בלי עותק
  /// אסור להגיע לאיפוס.
  static Future<String?> create({
    required Map<String, String> environment,
    DateTime? now,
  }) async {
    final roaming = environment['APPDATA'];
    if (roaming == null) return null;
    final stamp = (now ?? DateTime.now())
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-');
    final target =
        p.join(roaming, 'otzaria', 'backups', 'before-clean-install-$stamp');

    var copied = false;
    for (final source in _sources(environment).entries) {
      final dir = Directory(source.value);
      if (!await dir.exists()) continue;
      final library = await _libraryPaths(source.value);
      copied = await _copy(dir, p.join(target, source.key), library) || copied;
    }
    return copied ? target : null;
  }

  static Future<List<String>> _libraryPaths(String root) async {
    final paths = <String>[];
    for (final name in ['library_path.txt', 'library_database_path.txt']) {
      final file = File(p.join(root, name));
      if (!await file.exists()) continue;
      final value = (await file.readAsString()).trim();
      if (value.isNotEmpty && !p.equals(value, root)) paths.add(value);
    }
    return paths;
  }

  static Future<bool> _copy(
    Directory source,
    String target,
    List<String> library, {
    bool atRoot = true,
    bool inBrowser = false,
  }) async {
    var copied = false;
    await for (final entry in source.list(followLinks: false)) {
      if (library.any((path) => p.equals(path, entry.path))) continue;
      final destination = p.join(target, p.basename(entry.path));
      if (entry is Directory) {
        final name = p.basename(entry.path).toLowerCase();
        if (_keptByReset.contains(name) ||
            (atRoot && _skippedAtRoot.contains(name)) ||
            (inBrowser && _browserCaches.contains(name))) {
          continue;
        }
        copied = await _copy(
              entry,
              destination,
              library,
              atRoot: false,
              inBrowser: inBrowser || (atRoot && name == 'webview2'),
            ) ||
            copied;
      } else if (entry is File) {
        await Directory(target).create(recursive: true);
        await entry.copy(destination);
        copied = true;
      }
    }
    return copied;
  }
}
