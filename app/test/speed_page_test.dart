import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/core/core_api.dart';
import 'package:lolo_vpn/core/models.dart';
import 'package:lolo_vpn/l10n/app_localizations.dart';
import 'package:lolo_vpn/l10n/app_localizations_en.dart';
import 'package:lolo_vpn/ui/speed_page.dart';
import 'package:material_ui/material_ui.dart';

SpeedTestResult _result(Map<String, Object?> j) => SpeedTestResult.fromJson(j);

final _good = _result({
  'at': '2026-12-30T21:00:00Z',
  'ok': true,
  'latency_ms': 84,
  'jitter_ms': 7,
  'download_bps': 94200000,
  'upload_bps': 312400000,
  'download_bytes': 60 * 1024 * 1024,
  'upload_bytes': 20 * 1024 * 1024,
  'duration_ms': 21000,
  'transport': 'h2',
  'server': 'DE',
});

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  final AppLocalizations l = AppLocalizationsEn();

  group('formatMbps', () {
    test('one decimal under 100, whole numbers above', () {
      expect(formatMbps(94200000), '94.2');
      expect(formatMbps(312400000), '312');
      expect(formatMbps(1500000), '1.5');
    });
    test('no figure is a dash', () {
      expect(formatMbps(0), '–');
      expect(formatMbps(-1), '–');
    });
  });

  group('SpeedTestResult', () {
    test('reads the core\'s answer', () {
      expect(_good.ok, isTrue);
      expect(_good.latencyMs, 84);
      expect(_good.jitterMs, 7);
      expect(_good.downloadBps, 94200000);
      expect(_good.uploadBps, 312400000);
      expect(_good.bytesUsed, 80 * 1024 * 1024);
      expect(_good.transport, 'h2');
      expect(_good.server, 'DE');
      expect(_good.at?.toUtc(), DateTime.utc(2026, 12, 30, 21));
    });
    test('the last test may be missing', () {
      final none = SpeedTestState.fromJson({'running': false, 'last': null});
      expect(none.last, isNull);
      final busy = SpeedTestState.fromJson({
        'running': true,
        'last': {'ok': false, 'error_code': 'no_network'},
      });
      expect(busy.running, isTrue);
      expect(busy.last!.ok, isFalse);
    });
  });

  group('words for a failed test', () {
    test('a code is said in the user\'s words', () {
      final r = _result({'ok': false, 'error_code': 'no_network'});
      expect(speedTestErrorText(l, r), l.failNoInternet);
    });
    test('without a code, the core\'s words or the plain failure', () {
      expect(
        speedTestErrorText(l, _result({'ok': false, 'error': 'boom'})),
        'boom',
      );
      expect(speedTestErrorText(l, _result({'ok': false})), l.speedTestFailed);
    });
    test('a refused test says why', () {
      expect(
        speedTestRefusalText(
          l,
          const CoreApiException(409, 'a speed test is already running'),
        ),
        l.speedTestBusy,
      );
      expect(
        speedTestRefusalText(
          l,
          const CoreApiException(409, 'the proxy is not running'),
        ),
        l.speedTestNeedsConnection,
      );
      expect(
        speedTestRefusalText(l, const CoreApiException(500, 'odd')),
        'odd',
      );
    });
  });

  group('SpeedTestPanel', () {
    testWidgets('runs a test and shows its figures', (tester) async {
      var runs = 0;
      final answer = Completer<SpeedTestResult>();
      await tester.pumpWidget(
        _app(
          SpeedTestPanel(
            connected: true,
            run: () {
              runs++;
              return answer.future;
            },
          ),
        ),
      );
      expect(find.text(l.speedTestStart), findsOneWidget);
      expect(find.text(l.speedTestDataNote), findsOneWidget);
      expect(find.text('–'), findsNWidgets(4));

      await tester.tap(find.text(l.speedTestStart));
      await tester.pump();
      expect(runs, 1);
      expect(find.text(l.speedTestRunning), findsOneWidget);
      // A second tap while it runs starts nothing.
      await tester.tap(find.text(l.speedTestRunning));
      await tester.pump();
      expect(runs, 1);

      answer.complete(_good);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('94.2'), findsOneWidget);
      expect(find.text('312'), findsOneWidget);
      expect(find.text('84'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(find.text(l.speedTestAgain), findsOneWidget);
      expect(
        find.textContaining('H2'),
        findsOneWidget,
        reason: 'the transport that carried it',
      );
    });

    testWidgets('waits for the connection', (tester) async {
      var runs = 0;
      await tester.pumpWidget(
        _app(
          SpeedTestPanel(
            connected: false,
            run: () async {
              runs++;
              return _good;
            },
          ),
        ),
      );
      expect(find.text(l.speedTestNeedsConnection), findsOneWidget);
      await tester.tap(find.text(l.speedTestStart));
      await tester.pump();
      expect(runs, 0);
    });

    testWidgets('shows the last test and a failure in words', (tester) async {
      await tester.pumpWidget(
        _app(
          SpeedTestPanel(
            connected: true,
            run: () async => _result({'ok': false, 'error_code': 'no_network'}),
            loadLast: () async =>
                SpeedTestState.fromJson({'running': false, 'last': null}),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text(l.speedTestStart));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.failNoInternet), findsOneWidget);
    });

    testWidgets('a refused test says so', (tester) async {
      await tester.pumpWidget(
        _app(
          SpeedTestPanel(
            connected: true,
            run: () async => throw const CoreApiException(
              409,
              'a speed test is already running',
            ),
          ),
        ),
      );
      await tester.tap(find.text(l.speedTestStart));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(l.speedTestBusy), findsOneWidget);
    });
  });
}
