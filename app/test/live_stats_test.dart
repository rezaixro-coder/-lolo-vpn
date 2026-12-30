import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/core/models.dart';
import 'package:lolo_vpn/ui/live_stats.dart';
import 'package:material_ui/material_ui.dart';

Traffic traffic(int up, int down, {int upRate = 0, int downRate = 0}) =>
    Traffic.fromJson({
      'up': up,
      'down': down,
      'up_rate': upRate,
      'down_rate': downRate,
    });

void main() {
  test('a session counts from the connect, not from the proxy start', () {
    final s = SessionStats();
    // Off: counted by the core, not by the session.
    s.note(traffic(500, 5000), connected: false);
    expect(s.active, isFalse);
    expect(s.sessionBytes, 0);
    expect(s.down, isEmpty);

    s.note(traffic(600, 6000), connected: true);
    expect(s.active, isTrue);
    expect(s.sessionBytes, 0);
    s.note(traffic(700, 8000, upRate: 10, downRate: 2000), connected: true);
    expect(s.sessionBytes, 100 + 2000);
    expect(s.down.last, 2000);
    expect(s.up.last, 10);
    expect(s.peak, 2000);
  });

  test('a proxy started again keeps what the session counted', () {
    final s = SessionStats();
    s.note(traffic(0, 1000), connected: true);
    s.note(traffic(0, 4000), connected: true);
    expect(s.sessionBytes, 3000);
    // The count starts again from zero.
    s.note(traffic(0, 500), connected: true);
    expect(s.sessionBytes, 3500);
    s.note(traffic(100, 900), connected: true);
    expect(s.sessionBytes, 4000);
  });

  test('off keeps the last session; the next connect starts a new one', () {
    final s = SessionStats();
    s.note(traffic(0, 0), connected: true);
    s.note(traffic(0, 2048, downRate: 5), connected: true);
    s.note(traffic(0, 2048), connected: false);
    expect(s.active, isFalse);
    expect(s.sessionBytes, 2048);
    s.note(traffic(0, 9000), connected: true);
    expect(s.sessionBytes, 0);
    expect(s.down, [0]);
  });

  test('the sparkline keeps about a minute', () {
    final s = SessionStats();
    for (var i = 0; i < SessionStats.samples + 10; i++) {
      s.note(traffic(i, i, downRate: i), connected: true);
    }
    expect(s.down.length, SessionStats.samples);
    expect(s.down.first, 10);
    expect(s.down.last, SessionStats.samples + 9);
  });

  test('no traffic in a status notes nothing', () {
    final s = SessionStats()..note(null, connected: true);
    expect(s.active, isFalse);
  });

  test('signal bars follow the real delay, WARP allowed twice as long', () {
    expect(pingBars(0), 0);
    expect(pingBars(-1), 0);
    expect(pingBars(90), 4);
    expect(pingBars(149), 4);
    expect(pingBars(150), 3);
    expect(pingBars(450), 2);
    expect(pingBars(600), 1);
    expect(pingBars(5000), 1);
    expect(pingBars(250, throughWarp: true), 4);
    expect(pingBars(900, throughWarp: true), 2);
  });

  test('the sparkline ends at the right edge, scaled to the peak', () {
    final pts = Sparkline.points([0, 50, 100], const Size(100, 40), 100, 5);
    expect(pts.last, const Offset(100, 0));
    expect(pts.first, const Offset(50, 40));
    expect(pts[1], const Offset(75, 20));
  });

  testWidgets('the bars fill as many as asked', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: PingBars(filled: 2, color: Colors.green)),
      ),
    );
    final boxes = tester
        .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
        .map((c) => (c.decoration! as BoxDecoration).color)
        .toList();
    expect(boxes.length, 4);
    expect(boxes.where((c) => c == Colors.green).length, 2);
  });
}
