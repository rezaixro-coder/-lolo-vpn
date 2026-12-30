import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/core/core_api.dart';

// Apart from speed_page_test.dart: a widget test's binding answers every
// HTTP request with 400, and this one talks to a local fixture.
void main() {
  group('CoreApi.speedTest', () {
    late HttpServer server;
    late CoreApi api;
    final seen = <String>[];

    setUp(() async {
      seen.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        await utf8.decoder.bind(req).join();
        seen.add('${req.method} ${req.uri.path}');
        req.response.headers.contentType = ContentType.json;
        if (req.method == 'POST') {
          req.response.write(
            jsonEncode({'ok': true, 'latency_ms': 50, 'download_bps': 8e6}),
          );
        } else {
          req.response.write(jsonEncode({'running': false, 'last': null}));
        }
        await req.response.close();
      });
      api = CoreApi(
        CoreEndpoint(Uri.parse('http://127.0.0.1:${server.port}'), 't'),
      );
    });

    tearDown(() async {
      api.close();
      await server.close(force: true);
    });

    test('posts the test and reads the last one', () async {
      final r = await api.speedTest();
      expect(r.ok, isTrue);
      expect(r.latencyMs, 50);
      expect(r.downloadBps, 8000000);
      final state = await api.speedTestState();
      expect(state.last, isNull);
      expect(seen, ['POST /api/speedtest', 'GET /api/speedtest']);
    });

    test('waits at least a minute, longer than the core\'s own limit', () {
      expect(
        CoreApi.speedTestTimeout,
        greaterThanOrEqualTo(const Duration(seconds: 60)),
      );
    });
  });
}
