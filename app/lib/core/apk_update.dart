import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_info.dart';
import 'android_core.dart';
import 'updates.dart';

/// Where Android's update is.
enum ApkPhase {
  /// Nothing under way: the notice offers Update.
  idle,

  /// The APK downloads ([ApkUpdateState.progress]).
  downloading,

  /// Its size and checksum are checked.
  verifying,

  /// Downloaded and checked: Android's installer was shown, or Install
  /// shows it again (after the user backed out of it).
  ready,

  /// Android asks the user to let this app install apps: the settings page
  /// is open, and the installer opens by itself once the user allows it
  /// and comes back.
  permission,

  /// It failed ([ApkUpdateState.error]): the notice offers the download in
  /// the browser, or another try.
  failed,
}

/// Android's update as the notice shows it.
@immutable
class ApkUpdateState {
  const ApkUpdateState(
    this.phase, {
    this.version = '',
    this.progress,
    this.error = '',
    this.path = '',
  });

  static const idle = ApkUpdateState(ApkPhase.idle);

  final ApkPhase phase;
  final String version;

  /// 0 to 1 while downloading; null while the size is unknown.
  final double? progress;
  final String error;

  /// The downloaded APK, once [ApkPhase.ready].
  final String path;

  bool get busy => phase == ApkPhase.downloading || phase == ApkPhase.verifying;
}

/// The APK of [release] for processor [abi]: its own when the release has
/// one, else the universal one (the same choice as the Download button,
/// downloadUrl). [file] is the name the checksum list gives it.
({String key, String url, String file})? apkDownload(
  Release release,
  String abi,
) {
  if (release.downloads.isNotEmpty) {
    final key = release.downloads.containsKey(abi) ? abi : 'universal';
    final asset = release.downloads[key];
    if (asset == null) return null;
    return (key: key, url: asset.url, file: asset.file);
  }
  if (!release.url.contains('/releases/tag/')) return null;
  final url = apkUrl(release.url, abi);
  return (key: apkName(abi), url: url, file: Uri.parse(url).pathSegments.last);
}

/// A checksum list (`sha256sum` output: "HEX  NAME" lines, comments
/// after #): the lowercase SHA-256 of each file by name.
Map<String, String> parseChecksums(String text) {
  final sums = <String, String>{};
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final match = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line);
    if (match == null) continue;
    sums[match[2]!.trim()] = match[1]!.toLowerCase();
  }
  return sums;
}

/// The places to download [url] from: itself, then through each of the
/// manifest's [mirrors] (prefixes put before a GitHub URL).
List<Uri> downloadSources(String url, List<String>? mirrors) => [
  Uri.parse(url),
  if (url.startsWith('https://github.com/'))
    for (final m in mirrors ?? const <String>[]) Uri.parse('$m$url'),
];

/// Downloads [sources] (the first that works) to [target], going on from
/// a partial `.part` file left by an earlier try (an HTTP range request),
/// and tries again [attempts] times with a growing pause. [onProgress]
/// gets the bytes so far and the whole size (0 while unknown). The file's
/// size is checked against the server's; the result is the size.
Future<int> downloadFile(
  List<Uri> sources,
  File target, {
  required HttpClient client,
  void Function(int done, int total)? onProgress,
  int attempts = 4,
  Duration pause = const Duration(seconds: 2),
}) async {
  final part = File('${target.path}.part');
  Object? lastError;
  for (var attempt = 0; attempt < attempts; attempt++) {
    if (attempt > 0) await Future<void>.delayed(pause * attempt);
    // Each try goes on with the next source after a failure.
    final source = sources[attempt % sources.length];
    try {
      final size = await _downloadOnce(source, part, client, onProgress);
      if (target.existsSync()) target.deleteSync();
      part.renameSync(target.path);
      return size;
    } on Exception catch (e) {
      lastError = e;
    }
  }
  throw lastError ?? const HttpException('download failed');
}

Future<int> _downloadOnce(
  Uri url,
  File part,
  HttpClient client,
  void Function(int done, int total)? onProgress,
) async {
  var have = part.existsSync() ? part.lengthSync() : 0;
  final request = await client.getUrl(url);
  if (have > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
  final response = await request.close();
  int total;
  if (response.statusCode == HttpStatus.partialContent && have > 0) {
    final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final match = RegExp(r'^bytes (\d+)-\d+/(\d+|\*)$').firstMatch(range);
    if (match == null || int.parse(match[1]!) != have) {
      // Not where the file stopped: start again.
      await response.drain<void>();
      part.deleteSync();
      throw const HttpException('the server resumed at the wrong place');
    }
    total = int.tryParse(match[2]!) ?? 0;
  } else if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
      have > 0) {
    // The part file is whole already, or longer than the file: the
    // server says how long the file is.
    await response.drain<void>();
    final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final size = int.tryParse(range.split('/').last) ?? -1;
    if (size == have) return have;
    part.deleteSync();
    throw const HttpException('the partial download did not match');
  } else if (response.statusCode == HttpStatus.ok) {
    have = 0;
    total = response.contentLength < 0 ? 0 : response.contentLength;
  } else {
    await response.drain<void>();
    throw HttpException('HTTP ${response.statusCode}', uri: url);
  }
  final sink = part.openWrite(
    mode: have > 0 ? FileMode.append : FileMode.write,
  );
  var done = have;
  try {
    await for (final chunk in response) {
      sink.add(chunk);
      done += chunk.length;
      onProgress?.call(done, total);
    }
  } finally {
    await sink.close();
  }
  if (total > 0 && done != total) {
    throw HttpException('incomplete download: $done of $total bytes', uri: url);
  }
  if (done == 0) throw HttpException('empty download', uri: url);
  return done;
}

/// Android's own update, done in the app: Update downloads the release's
/// APK for this phone into the app's cache (with its progress in the
/// notice, going on where a broken download stopped), checks its size and
/// its SHA-256 against the release's SHA256SUMS.txt, then opens Android's
/// installer for it. The first time Android asks the user to let LOLO VPN
/// install apps; the installer opens by itself once they allow it and come
/// back. Android installs it only over this app, signed with the same key.
/// When any of it fails, the notice says why and offers the download in
/// the browser.
abstract final class ApkUpdate {
  static final state = ValueNotifier<ApkUpdateState>(ApkUpdateState.idle);

  /// What the app asks Android for, replaced in tests.
  @visibleForTesting
  static Future<String> Function() abi = AndroidCore.abi;
  @visibleForTesting
  static Future<String> Function() updateDir = AndroidCore.updateDir;
  @visibleForTesting
  static Future<String?> Function(String path) sha256 = AndroidCore.sha256;
  @visibleForTesting
  static Future<String> Function(String path) installApk =
      AndroidCore.installApk;

  /// The proxy for the download ("host:port"), as the update check uses.
  @visibleForTesting
  static String? Function() proxy = () => Updates.proxy;

  @visibleForTesting
  static int attempts = 4;
  @visibleForTesting
  static Duration pause = const Duration(seconds: 2);

  /// Forgets everything, for the next test.
  @visibleForTesting
  static void reset() {
    state.value = ApkUpdateState.idle;
    abi = AndroidCore.abi;
    updateDir = AndroidCore.updateDir;
    sha256 = AndroidCore.sha256;
    installApk = AndroidCore.installApk;
    proxy = () => Updates.proxy;
    attempts = 4;
    pause = const Duration(seconds: 2);
  }

  /// Removes downloaded APKs that are not newer than this version (one
  /// that was installed, or given up for a newer one), at the app's start.
  static Future<void> cleanUp({String current = appVersion}) async {
    try {
      final dir = Directory(await updateDir());
      if (!dir.existsSync()) return;
      for (final f in dir.listSync().whereType<File>()) {
        final m = RegExp(r'^LOLO-VPN-(\d+\.\d+\.\d+)-')
            .firstMatch(f.uri.pathSegments.last);
        if (m == null || !newerVersion(m[1]!, current)) f.deleteSync();
      }
    } on Object {
      // Only the cache: Android clears it when it needs the room.
    }
  }

  /// Update (and Install, Try again): downloads and checks [release]'s APK
  /// unless it is here already, then opens the installer.
  static Future<void> start(Release release) async {
    final now = state.value;
    if (now.busy && now.version == release.version) return;
    if ((now.phase == ApkPhase.ready || now.phase == ApkPhase.permission) &&
        now.version == release.version &&
        File(now.path).existsSync()) {
      await _install(release.version, now.path);
      return;
    }
    state.value = ApkUpdateState(
      ApkPhase.downloading,
      version: release.version,
    );
    final String path;
    try {
      path = await _fetch(release);
    } on Object catch (e) {
      state.value = ApkUpdateState(
        ApkPhase.failed,
        version: release.version,
        error: _describe(e),
      );
      return;
    }
    await _install(release.version, path);
  }

  static Future<String> _fetch(Release release) async {
    final choice = apkDownload(
      release,
      await abi().catchError((Object _) => ''),
    );
    if (choice == null) {
      throw const FormatException('No APK for this phone in this release');
    }
    final dir = await updateDir();
    if (dir.isEmpty) {
      throw const FileSystemException('No folder for the update');
    }
    final folder = Directory(dir)..createSync(recursive: true);
    final name = 'LOLO-VPN-${release.version}-${choice.key}.apk';
    // Older downloads go; a part of this one stays, to go on from.
    for (final f in folder.listSync().whereType<File>()) {
      final base = f.uri.pathSegments.last;
      if (base != name && base != '$name.part') f.deleteSync();
    }
    final target = File('${folder.path}${Platform.pathSeparator}$name');
    final via = proxy();
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30)
      ..findProxy = (_) => via == null ? 'DIRECT' : 'PROXY $via; DIRECT';
    try {
      // The checksum first: without the list (an older release, or it
      // cannot be fetched) the size alone is checked, and Android itself
      // installs only an APK signed like this app.
      String? expected;
      if (release.checksumsUrl.isNotEmpty) {
        final list = await _text(
          downloadSources(release.checksumsUrl, release.mirrors),
          client,
        );
        if (list != null) {
          expected = parseChecksums(list)[choice.file];
          if (expected == null) {
            throw FormatException('${choice.file} is not in the checksum list');
          }
        }
      }
      if (target.existsSync()) target.deleteSync();
      await downloadFile(
        downloadSources(choice.url, release.mirrors),
        target,
        client: client,
        attempts: attempts,
        pause: pause,
        onProgress: (done, total) => state.value = ApkUpdateState(
          ApkPhase.downloading,
          version: release.version,
          progress: total > 0 ? done / total : null,
        ),
      );
      state.value = ApkUpdateState(
        ApkPhase.verifying,
        version: release.version,
      );
      if (expected != null) {
        final actual = (await sha256(target.path))?.toLowerCase();
        if (actual != expected) {
          target.deleteSync();
          throw const FormatException(
            'The downloaded file is damaged (its checksum does not match)',
          );
        }
      }
      return target.path;
    } finally {
      client.close(force: true);
    }
  }

  /// The checksum list's text, or null when none of [sources] gives it.
  static Future<String?> _text(List<Uri> sources, HttpClient client) async {
    for (final url in sources) {
      try {
        final request = await client.getUrl(url);
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          continue;
        }
        return await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
      } on Exception {
        // The next source.
      }
    }
    return null;
  }

  static Future<void> _install(String version, String path) async {
    String answer;
    try {
      answer = await installApk(path);
    } on Object catch (e) {
      answer = _describe(e);
    }
    installAnswered(answer, version: version, path: path);
  }

  /// What Android said about the install: started (its installer is
  /// shown), permission (the settings page to allow installs is open),
  /// denied (the user came back without allowing), or why it failed. Also
  /// the answer Android sends by itself once the user comes back from the
  /// settings page.
  static void installAnswered(String answer, {String? version, String? path}) {
    final now = state.value;
    final v = version ?? now.version;
    final p = path ?? now.path;
    state.value = switch (answer) {
      'started' => ApkUpdateState(ApkPhase.ready, version: v, path: p),
      'permission' => ApkUpdateState(ApkPhase.permission, version: v, path: p),
      'denied' => ApkUpdateState(ApkPhase.ready, version: v, path: p),
      _ => ApkUpdateState(ApkPhase.failed, version: v, path: p, error: answer),
    };
  }

  static String _describe(Object e) => switch (e) {
    HttpException(:final message) => message,
    FileSystemException(:final message, :final osError) =>
      osError == null ? message : '$message: ${osError.message}',
    SocketException(:final message) => message,
    FormatException(:final message) => message,
    TimeoutException() => 'The download timed out',
    _ => '$e',
  };
}
