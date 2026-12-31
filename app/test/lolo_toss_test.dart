import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/ui/lolo_mascot.dart';
import 'package:lolo_vpn/ui/lolo_toss.dart';
import 'package:lolo_vpn/ui/lolo_toss_physics.dart';
import 'package:material_ui/material_ui.dart';

const bounds = LoloTossBounds(0, 0, 400, 800);

/// Steps [body] in 60 fps frames for [seconds], collecting the bounces.
List<LoloTossImpact> run(LoloTossPhysics body, double seconds) {
  final impacts = <LoloTossImpact>[];
  for (var t = 0.0; t < seconds; t += 1 / 60) {
    impacts.addAll(body.step(1 / 60, bounds));
  }
  return impacts;
}

void main() {
  group('LoloTossPhysics', () {
    test('falls, bounces lower each time, lands and rests on the floor', () {
      final body = LoloTossPhysics(radius: 50, x: 200, y: 100);
      final impacts = run(body, 6);
      final floor = impacts
          .where((i) => i.surface == LoloTossSurface.floor)
          .toList();
      expect(floor.length, greaterThan(2));
      // The first hit is about as fast as a fall of 650 px makes him.
      expect(
        floor.first.speed,
        closeTo(math.sqrt(2 * LoloTossPhysics.gravity * 650), 60),
      );
      for (var i = 1; i < floor.length; i++) {
        expect(floor[i].speed, lessThan(floor[i - 1].speed));
      }
      expect(body.resting, isTrue);
      expect(body.onFloor, isTrue);
      expect(body.y, 800 - 50);
      expect(body.x, 200);
    });

    test('bounces off a wall with damping and turns his spin', () {
      final body = LoloTossPhysics(radius: 50, x: 200, y: 400)..fling(2000, 0);
      expect(body.spin, greaterThan(0));
      final impacts = <LoloTossImpact>[];
      while (impacts.isEmpty) {
        impacts.addAll(body.step(1 / 60, bounds));
      }
      final hit = impacts.single;
      expect(hit.surface, LoloTossSurface.right);
      expect(body.x, inInclusiveRange(300, 350));
      expect(body.vx, lessThan(0));
      expect(body.vx.abs(), closeTo(hit.speed * LoloTossPhysics.wallBounce, 1));
      expect(body.spin, lessThan(0));
    });

    test('bounces off the ceiling and the left wall too', () {
      final body = LoloTossPhysics(radius: 40, x: 200, y: 400)
        ..fling(-3000, -3000);
      final surfaces = run(body, 1).map((i) => i.surface).toSet();
      expect(
        surfaces,
        containsAll([LoloTossSurface.ceiling, LoloTossSurface.left]),
      );
      // Never through a wall.
      expect(body.x, greaterThanOrEqualTo(40));
      expect(body.y, greaterThanOrEqualTo(40));
    });

    test('caps a fling at maxSpeed', () {
      final body = LoloTossPhysics(radius: 50)..fling(30000, -40000);
      final speed = math.sqrt(body.vx * body.vx + body.vy * body.vy);
      expect(speed, closeTo(LoloTossPhysics.maxSpeed, 1e-6));
      expect(body.vx / body.vy, closeTo(-0.75, 1e-9));
    });

    test('a hit squashes him against the surface and he springs back', () {
      final body = LoloTossPhysics(radius: 50, x: 200, y: 100);
      final impacts = <LoloTossImpact>[];
      while (impacts.isEmpty) {
        impacts.addAll(body.step(1 / 60, bounds));
      }
      expect(impacts.single.hard, isTrue);
      expect(body.squashSurface, LoloTossSurface.floor);
      expect(body.squash, greaterThan(0.05));
      expect(body.squash, lessThanOrEqualTo(LoloTossPhysics.maxSquash));
      // Held in the air, the squash settles within a second.
      body.relax(1);
      expect(body.squash.abs(), lessThan(0.005));
    });

    test('only fast hits are hard', () {
      expect(const LoloTossImpact(LoloTossSurface.floor, 300).hard, isFalse);
      expect(
        const LoloTossImpact(
          LoloTossSurface.left,
          LoloTossPhysics.hardImpact,
        ).hard,
        isTrue,
      );
    });

    test('rolls to a stop on the floor and stands up again', () {
      final body = LoloTossPhysics(radius: 50, x: 100, y: 700)..fling(1500, 0);
      var turned = 0.0;
      for (var t = 0.0; t < 8; t += 1 / 60) {
        body.step(1 / 60, bounds);
        turned = math.max(turned, body.angle.abs());
      }
      expect(turned, greaterThan(1)); // he rolled on the way
      expect(body.resting, isTrue);
      final turns = body.angle / (2 * math.pi);
      expect(turns, closeTo(turns.roundToDouble(), 1e-3));
    });

    test('a held body stays inside the walls and does not fall', () {
      final body = LoloTossPhysics(radius: 50, x: 200, y: 400)
        ..hold(-100, 2000, bounds);
      expect(body.x, 50);
      expect(body.y, 750);
      body.relax(1);
      expect(body.y, 750);
    });
  });

  group('LoloHopPath', () {
    test('hops from where he rests to his place', () {
      final path = LoloHopPath(fromX: 50, fromY: 700, toX: 300, toY: 300);
      // About 472 px in hops of at most 120.
      expect(path.hops, 4);
      expect(path.seconds, closeTo(4 * path.hopSeconds, 1e-9));
      expect(path.at(0), (50.0, 700.0));
      expect(path.at(path.seconds), (300.0, 300.0));
      // Mid-hop he is above the straight way.
      final mid = path.hopSeconds / 2;
      final straightY = 700 + (300 - 700) * (mid / path.seconds);
      expect(path.at(mid).$2, lessThan(straightY - path.height));
      expect(path.hopAt(path.hopSeconds * 1.5), 1);
      expect(path.hopAt(path.seconds + 1), path.hops);
    });

    test('one hop for a short way', () {
      final path = LoloHopPath(fromX: 0, fromY: 0, toX: 10, toY: 0);
      expect(path.hops, 1);
    });
  });

  group('LoloTossable', () {
    const size = 132.0;

    /// A button with LOLO standing over its lower right part, like the
    /// switch on the home page.
    Widget app({
      required VoidCallback onTap,
      bool still = false,
      ScrollController? scroll,
    }) {
      Widget page = SizedBox(
        width: 400,
        height: 300,
        child: Stack(
          children: [
            Positioned(
              left: 50,
              top: 50,
              width: 200,
              height: 200,
              child: ElevatedButton(onPressed: onTap, child: const Text('go')),
            ),
            const Positioned(
              left: 150,
              top: 150,
              child: LoloTossable(
                size: size,
                restDuration: Duration(milliseconds: 500),
                haptics: false,
                child: LoloMascot(connected: false, size: size),
              ),
            ),
          ],
        ),
      );
      if (scroll != null) {
        page = SingleChildScrollView(
          controller: scroll,
          child: Column(children: [page, const SizedBox(height: 2000)]),
        );
      }
      return MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: Scaffold(
              body: Align(alignment: Alignment.topLeft, child: page),
            ),
          ),
        ),
      );
    }

    LoloTossableState state(WidgetTester tester) =>
        tester.state<LoloTossableState>(find.byType(LoloTossable));

    // His body's middle and a corner of his square that is not his body.
    const body = Offset(150 + size * 0.5, 150 + size * 0.53);
    const corner = Offset(150 + 6, 150 + 6);

    test('his body is the ellipse in his square', () {
      expect(LoloTossable.onBody(const Offset(66, 70), size), isTrue);
      expect(LoloTossable.onBody(const Offset(4, 4), size), isFalse);
      expect(LoloTossable.onBody(const Offset(128, 128), size), isFalse);
    });

    testWidgets('a tap on him still reaches the switch under him', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(app(onTap: () => taps++));
      await tester.tapAt(body);
      await tester.pump();
      expect(taps, 1);
      expect(state(tester).phase, LoloTossPhase.home);
      // Off his body, too.
      await tester.tapAt(corner);
      await tester.pump();
      expect(taps, 2);
    });

    testWidgets('a fling throws him; he lands, rests and hops home', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(app(onTap: () => taps++));
      expect(find.byType(LoloSpriteCell), findsNothing);

      await tester.flingFrom(body, const Offset(120, -160), 1800);
      await tester.pump();
      final s = state(tester);
      expect(s.phase, LoloTossPhase.flying);
      expect(taps, 0, reason: 'a grab is not a tap of the switch');
      // He flies in the overlay; his place by the switch is empty.
      expect(find.byType(LoloSpriteCell), findsOneWidget);
      expect(
        tester
            .widget<Visibility>(
              find.descendant(
                of: find.byType(LoloTossable),
                matching: find.byType(Visibility),
              ),
            )
            .visible,
        isFalse,
      );

      final seen = <LoloTossPhase>{};
      final xs = <double>[];
      for (var i = 0; i < 60 * 12 && s.phase != LoloTossPhase.home; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        seen.add(s.phase);
        if (s.body != null) xs.add(s.body!.x);
      }
      expect(
        seen,
        containsAll([LoloTossPhase.resting, LoloTossPhase.returning]),
      );
      expect(s.phase, LoloTossPhase.home);
      expect(xs.reduce(math.max), greaterThan(body.dx + 40));
      expect(find.byType(LoloSpriteCell), findsNothing);
      expect(taps, 0);
    });

    testWidgets('dragging holds him under the finger', (tester) async {
      await tester.pumpWidget(app(onTap: () {}));
      final g = await tester.startGesture(body);
      await g.moveBy(const Offset(20, 0));
      await g.moveBy(const Offset(100, 200));
      await tester.pump();
      final s = state(tester);
      expect(s.phase, LoloTossPhase.held);
      expect(s.body!.x, closeTo(150 + size / 2 + 120, 1));
      expect(s.body!.y, closeTo(150 + size / 2 + 200, 1));
      // Held, he does not fall.
      final y = s.body!.y;
      await tester.pump(const Duration(milliseconds: 300));
      expect(s.body!.y, y);
      await g.up();
      await tester.pump();
      expect(s.phase, LoloTossPhase.flying);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a grab wins over the page scroll', (tester) async {
      final scroll = ScrollController();
      await tester.pumpWidget(app(onTap: () {}, scroll: scroll));
      await tester.dragFrom(body, const Offset(0, -120));
      await tester.pump();
      expect(scroll.offset, 0);
      expect(state(tester).phase, isNot(LoloTossPhase.home));
      // A drag elsewhere still scrolls.
      await tester.pumpWidget(app(onTap: () {}, scroll: scroll));
      await tester.dragFrom(const Offset(380, 290), const Offset(0, -120));
      await tester.pump();
      expect(scroll.offset, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with reduced motion a grab only wobbles him', (tester) async {
      await tester.pumpWidget(app(onTap: () {}, still: true));
      await tester.dragFrom(body, const Offset(200, -200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(state(tester).phase, LoloTossPhase.home);
      expect(find.byType(LoloSpriteCell), findsNothing);
      expect(
        find.descendant(
          of: find.byType(LoloTossable),
          matching: find.byType(Transform),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle();
    });
  });
}
