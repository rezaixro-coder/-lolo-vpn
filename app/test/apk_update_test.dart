import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/app_info.dart';
import 'package:lolo_vpn/core/apk_update.dart';

/// A release server on loopback: [files] by path, served whole or from a
/// "Range: bytes=N-" on; [failFirst] paths answer 500 the first time.
/// [requests] gets "path range" for each request.
Future<String> serveFiles(
  Map<String, String> files, {
  List<String>? requests,
  Set<String>? failFirst,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  final failed = <String>{};
  server.listen((req) async {
    final path = req.uri.path;
    final range = req.headers.value(HttpHeaders.rangeHeader);
    requests?.add('$path ${range ?? '-'}');
    final body = files[path];
    final res = req.response;
    if (failFirst != null && failFirst.contains(path) && failed.add(path)) {
      res.statusCode = 500;
      await res.close();
      return;
    }
    if (body == null) {
      res.statusCode = 404;
      await res.close();
      return;
    }
    final bytes = utf8.encode(body);
    final from = range == null
        ? 0
        : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)![1]!);
    if (from >= bytes.length) {
      res.statusCode = 416;
      res.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes */${bytes.length}',
      );
      await res.close();
      return;
    }
    if (from > 0) {
      res.statusCode = 206;
      res.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $from-${bytes.length - 1}/${bytes.length}',
      );
    }
    res.contentLength = bytes.length - from;
    res.add(bytes.sublist(from));
    await res.close();
  });
  return 'http://127.0.0.1:${server.port}';
}

void main() {
  final body = List.filled(4000, 'apk-bytes ').join();
  const hash =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  const arm = 'LOLO-VPN-Android-arm64-v8a.apk';
  const universal = 'LOLO-VPN-Android-universal.apk';

  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('apk_update_test');
    ApkUpdate.reset();
    ApkUpdate.updateDir = () async => dir.path;
    ApkUpdate.abi = () async => 'arm64-v8a';
    ApkUpdate.proxy = () => null;
    ApkUpdate.pause = Duration.zero;
    // The checksum Android computes: the right one for the right bytes.
    ApkUpdate.sha256 = (path) async =>
        File(path).readAsStringSync() == body ? hash : 'f' * 64;
  });
  tearDown(() {
    ApkUpdate.reset();
    dir.deleteSync(recursive: true);
  });

  Release release(String base, {String checksums = '/v/SHA256SUMS.txt'}) =>
      Release(
        '9.9.9',
        'https://github.com/o/r/releases/tag/v9.9.9',
        checksumsUrl: checksums.isEmpty ? '' : '$base$checksums',
        signatureUrl: '$base/v/SHA256SUMS.txt.sig',
        downloads: {
          'arm64-v8a': ReleaseDownload(arm, '$base/v/$arm'),
          'universal': ReleaseDownload(universal, '$base/v/$universal'),
        },
      );

  test('the checksum list gives each file its SHA-256', () {
    final sums = parseChecksums(
      '${'A' * 64}  $arm\n'
      '${'b' * 64} *$universal\n'
      '# LOLO VPN version: 9.9.9\n'
      'not a line\n',
    );
    expect(sums, {arm: 'a' * 64, universal: 'b' * 64});
  });

  test('the APK is for this processor, else the universal one', () {
    final r = release('https://github.com/o/r/releases/download');
    expect(apkDownload(r, 'arm64-v8a')?.file, arm);
    expect(apkDownload(r, 'mips')?.key, 'universal');
    expect(apkDownload(r, '')?.file, universal);
    // A release from before the manifest: its file by name.
    final legacy = apkDownload(
      const Release('1.0.0', 'https://github.com/o/r/releases/tag/v1.0.0'),
      'x86_64',
    );
    expect(
      legacy?.url,
      'https://github.com/o/r/releases/download/v1.0.0/LOLO-VPN-Android-x86_64.apk',
    );
    expect(legacy?.file, 'LOLO-VPN-Android-x86_64.apk');
  });

  test('a GitHub download also goes through the mirrors', () {
    const url = 'https://github.com/o/r/releases/download/v1/a.apk';
    expect(downloadSources(url, ['https://mirror.example/']).map((u) => '$u'), [
      url,
      'https://mirror.example/$url',
    ]);
    expect(downloadSources('https://other.example/a.apk', ['https://m/']), [
      Uri.parse('https://other.example/a.apk'),
    ]);
  });

  test('a broken download goes on where it stopped', () async {
    final requests = <String>[];
    final base = await serveFiles({'/a.apk': body}, requests: requests);
    final target = File('${dir.path}/a.apk');
    File('${target.path}.part').writeAsStringSync(body.substring(0, 1234));
    final progress = <double>[];
    final client = HttpClient();
    addTearDown(client.close);
    final size = await downloadFile(
      [Uri.parse('$base/a.apk')],
      target,
      client: client,
      onProgress: (done, total) => progress.add(done / total),
    );
    expect(size, body.length);
    expect(target.readAsStringSync(), body);
    expect(File('${target.path}.part').existsSync(), isFalse);
    expect(requests, ['/a.apk bytes=1234-']);
    expect(progress.last, 1.0);
  });

  test('a failed download is tried again', () async {
    final requests = <String>[];
    final base = await serveFiles(
      {'/a.apk': body},
      requests: requests,
      failFirst: {'/a.apk'},
    );
    final target = File('${dir.path}/a.apk');
    final client = HttpClient();
    addTearDown(client.close);
    await downloadFile(
      [Uri.parse('$base/a.apk')],
      target,
      client: client,
      pause: Duration.zero,
    );
    expect(target.readAsStringSync(), body);
    expect(requests, ['/a.apk -', '/a.apk -']);
  });

  test('a download that never works says why', () async {
    final base = await serveFiles({});
    final client = HttpClient();
    addTearDown(client.close);
    await expectLater(
      downloadFile(
        [Uri.parse('$base/missing.apk')],
        File('${dir.path}/m.apk'),
        client: client,
        attempts: 2,
        pause: Duration.zero,
      ),
      throwsA(isA<HttpException>()),
    );
  });

  test('Update downloads, checks, then opens the installer', () async {
    final base = await serveFiles({
      '/v/SHA256SUMS.txt': '$hash  $arm\n${'c' * 64}  $universal\n',
      '/v/$arm': body,
    });
    final installs = <String>[];
    ApkUpdate.installApk = (path) async {
      installs.add(path);
      return 'permission';
    };
    final phases = <ApkPhase>[];
    void listen() => phases.add(ApkUpdate.state.value.phase);
    ApkUpdate.state.addListener(listen);
    addTearDown(() => ApkUpdate.state.removeListener(listen));

    await ApkUpdate.start(release(base));
    expect(installs, hasLength(1));
    expect(File(installs.single).readAsStringSync(), body);
    expect(installs.single, endsWith('LOLO-VPN-9.9.9-arm64-v8a.apk'));
    expect(phases.first, ApkPhase.downloading);
    expect(phases, contains(ApkPhase.verifying));
    // The user is asked to allow installs first.
    expect(ApkUpdate.state.value.phase, ApkPhase.permission);
    // Back with it allowed: Android opened the installer by itself.
    ApkUpdate.installAnswered('started');
    expect(ApkUpdate.state.value.phase, ApkPhase.ready);
    expect(ApkUpdate.state.value.path, installs.single);

    // Install again (backed out of the installer): no new download.
    ApkUpdate.installApk = (path) async {
      installs.add(path);
      return 'started';
    };
    await ApkUpdate.start(release(base));
    expect(installs, hasLength(2));
    expect(ApkUpdate.state.value.phase, ApkPhase.ready);
  });

  test('a damaged download is not installed', () async {
    final base = await serveFiles({
      '/v/SHA256SUMS.txt': '${'d' * 64}  $arm\n',
      '/v/$arm': body,
    });
    var installed = false;
    ApkUpdate.installApk = (path) async {
      installed = true;
      return 'started';
    };
    await ApkUpdate.start(release(base));
    final s = ApkUpdate.state.value;
    expect(installed, isFalse);
    expect(s.phase, ApkPhase.failed);
    expect(s.error, contains('checksum'));
    expect(dir.listSync(), isEmpty);
  });

  test('without the checksum list the size alone is checked', () async {
    final base = await serveFiles({'/v/$arm': body});
    ApkUpdate.installApk = (path) async => 'started';
    await ApkUpdate.start(release(base, checksums: ''));
    expect(ApkUpdate.state.value.phase, ApkPhase.ready);
  });

  test('a refused install shows as a failure', () async {
    final base = await serveFiles({
      '/v/SHA256SUMS.txt': '$hash  $arm\n',
      '/v/$arm': body,
    });
    ApkUpdate.installApk = (path) async => 'this device has no app installer';
    await ApkUpdate.start(release(base));
    expect(ApkUpdate.state.value.phase, ApkPhase.failed);
    expect(ApkUpdate.state.value.error, 'this device has no app installer');
  });

  test('old downloads go at the start', () async {
    for (final name in [
      'LOLO-VPN-1.0.1-universal.apk',
      'LOLO-VPN-2.0.0-universal.apk.part',
      'other.tmp',
    ]) {
      File('${dir.path}/$name').writeAsStringSync('x');
    }
    await ApkUpdate.cleanUp(current: '1.0.5');
    expect(dir.listSync().map((f) => f.uri.pathSegments.last), [
      'LOLO-VPN-2.0.0-universal.apk.part',
    ]);
  });
}
