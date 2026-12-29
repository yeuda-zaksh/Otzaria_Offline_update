import 'dart:io';

import 'package:otzaria_manager/otzaria_manager.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late Map<String, String> environment;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('otzaria-clean-');
    environment = {
      'APPDATA': p.join(temp.path, 'roaming'),
      'LOCALAPPDATA': p.join(temp.path, 'local'),
    };
  });

  tearDown(() => temp.deleteSync(recursive: true));

  File write(String path, [String content = 'x']) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  test('הגיבוי מעתיק נתוני משתמש ומדלג על ספרייה, מטמונים וגיבויים', () async {
    final root = p.join(environment['APPDATA']!, 'otzaria');
    write(p.join(root, 'app_preferences.hive'));
    write(p.join(root, 'databases', 'personal.db'));
    write(p.join(root, 'books', 'book.txt'));
    write(p.join(root, 'index', 'segment'));
    write(p.join(root, 'plugins', 'data', 'index', 'kept'));
    write(p.join(root, 'webview2', 'EBWebView', 'Local Storage', 'data'));
    write(p.join(root, 'webview2', 'EBWebView', 'Cache', 'blob'));
    write(p.join(root, 'backups', 'old.zip'));
    write(p.join(root, 'my-library', 'seforim.db'));
    write(p.join(root, 'library_path.txt'), p.join(root, 'my-library'));

    final target = await OtzariaSettingsBackup.create(environment: environment);

    expect(p.isWithin(p.join(root, 'backups'), target!), isTrue);
    final copied = p.join(target, 'roaming');
    expect(File(p.join(copied, 'app_preferences.hive')).existsSync(), isTrue);
    expect(
        File(p.join(copied, 'databases', 'personal.db')).existsSync(), isTrue);
    for (final skipped in ['books', 'index', 'backups', 'my-library']) {
      expect(Directory(p.join(copied, skipped)).existsSync(), isFalse,
          reason: skipped);
    }
    expect(File(p.join(root, 'app_preferences.hive')).existsSync(), isTrue);
    expect(
        File(p.join(copied, 'plugins', 'data', 'index', 'kept')).existsSync(),
        isTrue);
    final browser = p.join(copied, 'webview2', 'EBWebView');
    expect(File(p.join(browser, 'Local Storage', 'data')).existsSync(), isTrue);
    expect(Directory(p.join(browser, 'Cache')).existsSync(), isFalse);
  });

  test('בלי נתונים קיימים לא נוצרת תיקיית גיבוי', () async {
    expect(
      await OtzariaSettingsBackup.create(environment: environment),
      isNull,
    );
    expect(Directory(environment['APPDATA']!).existsSync(), isFalse);
  });

  // אין דרך להזריק לתהליך, ולכן נבדקים הדגלים עצמם.
  test('האשף הנקי מסמן רק את איפוס ההגדרות ולא נוגע בקיצור הדרך', () {
    expect(OtzariaInstaller.cleanInstallWizardArgs, [
      '/CURRENTUSER',
      '/MERGETASKS=resetsettings',
    ]);
  });
}
