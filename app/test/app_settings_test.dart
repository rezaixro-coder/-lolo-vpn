import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/app_settings.dart';
import 'package:lolo_vpn/core/core_process.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('app_settings_'));

  test(
    'announcement history and cache survive rapid successive saves',
    () async {
      final settings = AppSettings(file: File('${dir.path}/app-settings.json'));
      settings.update(
        announcementCache: [
          {'id': 'sample', 'enabled': true},
        ],
      );
      settings.update(announcementSeen: {'sample': 1});
      settings.update(announcementAcknowledged: {'sample': 1});
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      AppSettings saved;
      do {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        saved = await AppSettings.load(dir.path);
      } while (saved.announcementAcknowledged.isEmpty &&
          DateTime.now().isBefore(deadline));
      expect(saved.announcementCache.single['id'], 'sample');
      expect(saved.announcementSeen, {'sample': 1});
      expect(saved.announcementAcknowledged, {'sample': 1});
    },
  );
  tearDown(() => dir.deleteSync(recursive: true));

  test('defaults without a file', () async {
    final s = await AppSettings.load(dir.path);
    expect(s.language, '');
    expect(s.locale, isNull);
    expect(s.themeMode, ThemeMode.dark);
    expect(s.closeAction, CloseAction.ask);
    expect(s.signInMethod, SignInMethod.api);
    expect(s.firstRun, isTrue);
    // Starting with Windows is on until the user turns it off.
    expect(s.autostart, isTrue);
    // Connecting by itself is the user's choice.
    expect(s.autoConnect, isFalse);
  });

  test('saves and loads the choices', () async {
    final s = await AppSettings.load(dir.path);
    s.update(
      language: 'fa',
      themeMode: ThemeMode.dark,
      closeAction: CloseAction.tray,
      signInMethod: SignInMethod.browser,
      firstRun: false,
      autostart: false,
      autoConnect: true,
    );
    // update saves in the background.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final again = await AppSettings.load(dir.path);
    expect(again.locale, const Locale('fa'));
    expect(again.themeMode, ThemeMode.dark);
    expect(again.closeAction, CloseAction.tray);
    expect(again.signInMethod, SignInMethod.browser);
    expect(again.firstRun, isFalse);
    expect(again.autostart, isFalse);
    expect(again.autoConnect, isTrue);
  });

  test('keeps the connect count of the mascot', () async {
    final s = await AppSettings.load(dir.path);
    expect(s.mascotConnects, 0);
    expect(s.countConnect(), 1);
    expect(s.countConnect(), 2);
    // countConnect saves in the background.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final again = await AppSettings.load(dir.path);
    expect(again.mascotConnects, 2);
    expect(again.countConnect(), 3);
  });

  test('maps languages to routing regions', () {
    expect(AppSettings.regionForLanguage('fa'), 'ir');
    expect(AppSettings.regionForLanguage('zh'), 'cn');
    expect(AppSettings.regionForLanguage('ru'), 'ru');
    expect(AppSettings.regionForLanguage('en'), isNull);
    expect(AppSettings.suggestedRegion('en', 'TR'), 'tr');
    expect(AppSettings.suggestedRegion('en', 'US'), '');
    expect(AppSettings.suggestedRegion('fa', 'DE'), 'ir');
  });

  test('country detection covers every supported routing region', () {
    for (final region in AppSettings.regions.where(
      (region) => region.isNotEmpty,
    )) {
      expect(AppSettings.regionForCountries([region.toUpperCase()]), region);
      expect(AppSettings.regionForCountries(['', ' $region ']), region);
    }
    expect(AppSettings.regionForCountries([null, '', 'IR']), 'ir');
    expect(AppSettings.regionForCountries(['invalid', 'TR', 'IR']), 'tr');
    expect(AppSettings.regionForCountries(['US', 'IR', 'IR']), '');
    expect(AppSettings.regionForCountries(['DE', 'CN']), '');
    expect(AppSettings.regionForCountries([null, '', '']), '');
  });

  test('ignores unknown values', () async {
    File('${dir.path}/app-settings.json')
        .writeAsStringSync('{"language": "xx", "theme": "neon", "close": 7}');
    final s = await AppSettings.load(dir.path);
    expect(s.language, '');
    expect(s.themeMode, ThemeMode.dark);
    expect(s.closeAction, CloseAction.ask);
    expect(s.signInMethod, SignInMethod.api);
  });

  test('takes the core executable from --core', () {
    expect(
      CoreProcess.executableFrom(['--core=C:/bin/core.exe']),
      'C:/bin/core.exe',
    );
    expect(
      CoreProcess.executableFrom(const []),
      endsWith(
        Platform.isWindows ? r'core\lolo-vpn-core.exe' : 'core/lolo-vpn-core',
      ),
    );
  });

  test('keeps the starred locations', () async {
    final s = await AppSettings.load(dir.path);
    s.toggleFavourite('de');
    s.toggleFavourite('NL');
    expect(s.isFavourite('DE'), isTrue);
    s.toggleFavourite('nl');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final again = await AppSettings.load(dir.path);
    expect(again.favouriteLocations, {'DE'});
    expect(again.isFavourite('de'), isTrue);
    expect(again.isFavourite('NL'), isFalse);
  });

  test('a new install sees the introduction once', () async {
    final s = await AppSettings.load(dir.path);
    expect(s.showOnboarding, isTrue);
    // Saved before it was seen (the welcome page), it is still to come.
    s.update(firstRun: false);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((await AppSettings.load(dir.path)).showOnboarding, isTrue);
    s.update(showOnboarding: false);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((await AppSettings.load(dir.path)).showOnboarding, isFalse);
  });

  test('an install from before the introduction never sees it', () async {
    File('${dir.path}/app-settings.json')
        .writeAsStringSync('{"language": "en", "welcome_done": true}');
    final s = await AppSettings.load(dir.path);
    expect(s.firstRun, isFalse);
    expect(s.showOnboarding, isFalse);
  });
}
