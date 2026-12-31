import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'lolo_mascot.dart';
import 'lolo_toss_physics.dart';

/// What LOLO is doing with the toss.
enum LoloTossPhase {
  /// Standing by the switch (the [LoloTossable.child] shows).
  home,

  /// Held by a finger or the mouse.
  held,

  /// Thrown: flying, bouncing, rolling.
  flying,

  /// Lying where he landed for a moment.
  resting,

  /// Hopping back to the switch.
  returning,
}

/// Makes LOLO (the [child], a [LoloMascot] of [size]) a toy: grab him
/// with a finger or the mouse, drag him about and fling him. He flies with
/// the fling, gravity pulls him down, he bounces off the screen's edges
/// and its floor (LoloTossPhysics), squashes on each hit and tumbles in
/// the air; a hard hit makes him dizzy for a moment (and ticks a phone).
/// After a few seconds' rest he hops back to his place.
///
/// Only his body takes the pointer, and it lets a tap through to what is
/// under it (the switch): the grab starts once the pointer moves. With
/// reduced motion asked for, a grab only wobbles him where he stands.
class LoloTossable extends StatefulWidget {
  const LoloTossable({
    super.key,
    required this.size,
    required this.child,
    this.restDuration = const Duration(milliseconds: 2600),
    this.haptics,
  });

  /// The square LOLO is drawn in, the same as the mascot's.
  final double size;
  final Widget child;

  /// How long he lies where he landed before he hops home.
  final Duration restDuration;

  /// Whether a hard hit ticks the device: phones by default.
  final bool? haptics;

  /// His body within his square, as shares of [size]: an ellipse around
  /// the round body and feet of the sprites (art/mascot), leaving out the
  /// empty corners so the switch under them stays tappable.
  static const bodyCenter = Offset(0.5, 0.53);
  static const bodyRadii = Offset(0.42, 0.38);

  /// His body as a circle for the physics, as a share of [size].
  static const physicsRadius = 0.39;

  /// Whether [local] (in his square of [size]) is on his body.
  static bool onBody(Offset local, double size) {
    final dx = (local.dx / size - bodyCenter.dx) / bodyRadii.dx;
    final dy = (local.dy / size - bodyCenter.dy) / bodyRadii.dy;
    return dx * dx + dy * dy <= 1;
  }

  /// A dizzy spell after a hard hit.
  static const dizzyDuration = Duration(milliseconds: 1500);

  /// The sheet and cell he shows in the air, the middle of his roll: a
  /// ball that the toss turns.
  static const flightFrame = 10;

  @override
  State<LoloTossable> createState() => LoloTossableState();
}

/// The toss's state; [phase] is visible to tests.
class LoloTossableState extends State<LoloTossable>
    with TickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  Duration _lastTick = Duration.zero;

  /// The wobble shown instead of the toss when motion is reduced.
  late final AnimationController _wobble = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 550),
  );

  LoloTossPhase _phase = LoloTossPhase.home;
  LoloTossPhase get phase => _phase;

  OverlayEntry? _entry;
  LoloTossPhysics? _body;
  LoloTossPhysics? get body => _body;

  /// Where on him the pointer holds him, from his middle.
  Offset _grip = Offset.zero;

  /// His lean while held, from the drag's sideways speed.
  double _lean = 0;
  double _restFor = 0;
  double _dizzy = 0;
  double _clock = 0;
  LoloHopPath? _path;
  double _hopTime = 0;
  int _hop = 0;
  Duration _lastHaptic = Duration.zero;

  bool get _haptics =>
      widget.haptics ??
      (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS));

  bool get _still => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  @override
  void dispose() {
    _ticker.dispose();
    _wobble.dispose();
    _removeEntry();
    super.dispose();
  }

  void _removeEntry() {
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }

  RenderBox? get _overlayBox =>
      Overlay.maybeOf(context, rootOverlay: true)?.context.findRenderObject()
          as RenderBox?;

  /// The walls: the overlay less the system bars.
  LoloTossBounds _bounds(RenderBox overlay) {
    final pad = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final s = overlay.size;
    return LoloTossBounds(
      pad.left,
      pad.top,
      math.max(pad.left, s.width - pad.right),
      math.max(pad.top, s.height - pad.bottom),
    );
  }

  /// His middle while he stands at home, in the overlay's pixels.
  Offset? _homeCenter(RenderBox overlay) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    final size = widget.size;
    return box.localToGlobal(Offset(size * 0.5, size * 0.5), ancestor: overlay);
  }

  void _grab(DragStartDetails d) {
    if (_still) {
      _wobble.forward(from: 0);
      return;
    }
    final overlay = _overlayBox;
    if (overlay == null) return;
    final pointer = overlay.globalToLocal(d.globalPosition);
    var body = _body;
    if (body == null || _phase == LoloTossPhase.home) {
      final home = _homeCenter(overlay);
      if (home == null) return;
      body = _body = LoloTossPhysics(
        radius: widget.size * LoloTossable.physicsRadius,
        x: home.dx,
        y: home.dy,
      );
    }
    _grip = pointer - Offset(body.x, body.y);
    _lean = 0;
    _path = null;
    _restFor = 0;
    for (final sheet in [
      LoloMove.roll.sheet,
      LoloMove.jump.sheet,
      LoloMood.sheet,
    ]) {
      precacheImage(AssetImage(sheet), context);
    }
    _setPhase(LoloTossPhase.held);
    if (_entry == null) {
      _entry = OverlayEntry(builder: _buildFlying);
      Overlay.of(context, rootOverlay: true).insert(_entry!);
    }
    _start();
  }

  void _drag(DragUpdateDetails d) {
    final body = _body;
    final overlay = _overlayBox;
    if (_phase != LoloTossPhase.held || body == null || overlay == null) {
      return;
    }
    final p = overlay.globalToLocal(d.globalPosition) - _grip;
    body.hold(p.dx, p.dy, _bounds(overlay));
    _lean = (_lean + d.delta.dx * 0.025).clamp(-0.6, 0.6);
    _entry?.markNeedsBuild();
  }

  void _letGo(DragEndDetails d) {
    final body = _body;
    if (_phase != LoloTossPhase.held || body == null) return;
    final v = d.velocity.pixelsPerSecond;
    body.angle = _lean * 0.6;
    body.fling(v.dx, v.dy);
    _setPhase(LoloTossPhase.flying);
  }

  void _cancel() {
    if (_phase == LoloTossPhase.held) _letGo(DragEndDetails());
  }

  void _setPhase(LoloTossPhase p) {
    if (_phase == p) return;
    final wasHome = _phase == LoloTossPhase.home;
    _phase = p;
    if (wasHome || p == LoloTossPhase.home) setState(() {});
    _entry?.markNeedsBuild();
  }

  void _start() {
    if (_ticker.isActive) return;
    _lastTick = Duration.zero;
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final dt = math.min(1 / 30, (elapsed - _lastTick).inMicroseconds / 1e6);
    _lastTick = elapsed;
    final body = _body;
    final overlay = _overlayBox;
    if (body == null || overlay == null || dt <= 0) return;
    _clock += dt;
    if (_dizzy > 0) _dizzy = math.max(0, _dizzy - dt);
    final bounds = _bounds(overlay);
    switch (_phase) {
      case LoloTossPhase.home:
        _ticker.stop();
        return;
      case LoloTossPhase.held:
        _lean *= math.exp(-6 * dt);
        body.relax(dt);
      case LoloTossPhase.flying || LoloTossPhase.resting:
        for (final hit in body.step(dt, bounds)) {
          if (hit.hard) {
            _dizzy = LoloTossable.dizzyDuration.inMicroseconds / 1e6;
            _tickDevice(elapsed);
          }
        }
        if (_phase == LoloTossPhase.flying && body.resting) {
          _restFor = 0;
          _setPhase(LoloTossPhase.resting);
        } else if (_phase == LoloTossPhase.resting) {
          if (!body.resting) {
            _setPhase(LoloTossPhase.flying);
          } else {
            _restFor += dt;
            final wait = widget.restDuration.inMicroseconds / 1e6;
            if (_restFor >= wait && _dizzy <= 0) _walkHome(overlay, body);
          }
        }
      case LoloTossPhase.returning:
        final path = _path!;
        _hopTime += dt;
        final hop = path.hopAt(_hopTime);
        if (hop != _hop) {
          _hop = hop;
          body.squashAgainst(LoloTossSurface.floor, 900);
        }
        final (x, y) = path.at(_hopTime);
        body
          ..x = x
          ..y = y;
        body.relax(dt);
        if (_hopTime >= path.seconds && body.squash.abs() < 0.01) {
          _comeHome();
          return;
        }
    }
    _entry?.markNeedsBuild();
  }

  void _walkHome(RenderBox overlay, LoloTossPhysics body) {
    final home = _homeCenter(overlay);
    if (home == null) {
      _comeHome();
      return;
    }
    body.angle = 0;
    _path = LoloHopPath(
      fromX: body.x,
      fromY: body.y,
      toX: home.dx,
      toY: home.dy,
    );
    _hopTime = 0;
    _hop = 0;
    _setPhase(LoloTossPhase.returning);
  }

  void _comeHome() {
    _ticker.stop();
    _removeEntry();
    _body = null;
    _path = null;
    _dizzy = 0;
    _setPhase(LoloTossPhase.home);
  }

  void _tickDevice(Duration now) {
    if (!_haptics || now - _lastHaptic < const Duration(milliseconds: 140)) {
      return;
    }
    _lastHaptic = now;
    HapticFeedback.lightImpact();
  }

  Map<Type, GestureRecognizerFactory> get _gestures => {
    _GrabRecognizer: GestureRecognizerFactoryWithHandlers<_GrabRecognizer>(
      () => _GrabRecognizer(debugOwner: this),
      (r) => r
        // He moves from where the finger came down, not from where the
        // drag won, so he stays under it.
        ..dragStartBehavior = DragStartBehavior.down
        ..onStart = _grab
        ..onUpdate = _drag
        ..onEnd = _letGo
        ..onCancel = _cancel,
    ),
  };

  /// The sprite cell he shows away from home.
  (String, int, int, int) _sprite() {
    final body = _body;
    if (_phase == LoloTossPhase.returning) {
      final path = _path!;
      // A hop of the jump sheet (three hops in its 24 cells) per hop.
      final t = path.hopProgress(_hopTime);
      final frame = _hopTime >= path.seconds
          ? 0
          : 1 + (t * 8).floor().clamp(0, 7);
      return (LoloMove.jump.sheet, frame, LoloMascot.columns, LoloMascot.rows);
    }
    if (_dizzy > 0 || _phase == LoloTossPhase.held) {
      // Worried: leaning while held, the resting pose when dizzy.
      final cell = LoloMood.worried.cell + (_dizzy > 0 ? 0 : 1);
      return (LoloMood.sheet, cell, LoloMood.columns, LoloMood.rows);
    }
    if (_phase == LoloTossPhase.flying && body != null && !body.onFloor) {
      return (
        LoloMove.roll.sheet,
        LoloTossable.flightFrame,
        LoloMascot.columns,
        LoloMascot.rows,
      );
    }
    return (LoloMove.clap.sheet, 0, LoloMascot.columns, LoloMascot.rows);
  }

  Widget _buildFlying(BuildContext context) {
    final body = _body;
    if (body == null) return const SizedBox.shrink();
    final size = widget.size;
    final r = body.radius;
    final s = body.squash;
    final n = body.squashSurface;
    // Flatter along the hit's normal, wider across it, kept against the
    // surface he hit.
    final along = 1 - s;
    final across = 1 + s * 0.55;
    final sx = n.normalX != 0 ? along : across;
    final sy = n.normalY != 0 ? along : across;
    final shift = Offset(n.normalX, n.normalY) * (s * r);
    final angle = _phase == LoloTossPhase.held ? _lean : body.angle;
    final (sheet, frame, columns, rows) = _sprite();
    final dizzy = _dizzy > 0 ? (_dizzy / 0.3).clamp(0.0, 1.0).toDouble() : 0.0;
    final half = size / 2;
    return Positioned(
      left: body.x - half,
      top: body.y - half,
      width: size,
      height: size,
      child: _BodyHit(
        size: size,
        enabled: true,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: _gestures,
          child: IgnorePointer(
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.translationValues(shift.dx, shift.dy, 0)
                ..scaleByDouble(sx, sy, 1, 1)
                ..rotateZ(angle),
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: [
                  // Its own layer: a flying frame only moves and turns it.
                  RepaintBoundary(
                    child: LoloSpriteCell(
                      sheet: sheet,
                      frame: frame,
                      columns: columns,
                      rows: rows,
                      size: size,
                    ),
                  ),
                  if (dizzy > 0)
                    Opacity(
                      opacity: dizzy,
                      child: CustomPaint(painter: LoloDizzyStars(_clock)),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final home = _phase == LoloTossPhase.home;
    final size = widget.size;
    return _BodyHit(
      size: size,
      enabled: home,
      child: RawGestureDetector(
        // Translucent: a tap on him still reaches the switch under him;
        // only a drag is his.
        behavior: HitTestBehavior.translucent,
        gestures: _gestures,
        child: AnimatedBuilder(
          animation: _wobble,
          builder: (context, child) {
            final t = _wobble.value;
            if (t == 0 || t == 1) return child!;
            return Transform.rotate(
              alignment: const Alignment(0, 0.8),
              angle: math.sin(t * math.pi * 3) * 0.12 * (1 - t),
              child: child,
            );
          },
          child: Visibility(
            visible: home,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// A drag that starts sooner than a pan does (half the touch slop), so a
/// grab of LOLO wins over the page's scroll and over a tap of the switch,
/// while a tap with no move still goes to the switch.
class _GrabRecognizer extends PanGestureRecognizer {
  _GrabRecognizer({super.debugOwner});

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) =>
      globalDistanceMoved.abs() >
      computeHitSlop(pointerDeviceKind, gestureSettings) * 0.5;
}

/// Takes the pointer only on LOLO's body (LoloTossable.onBody), and only
/// while [enabled]; elsewhere in his square the pointer passes by.
class _BodyHit extends SingleChildRenderObjectWidget {
  const _BodyHit({required this.size, required this.enabled, super.child});

  final double size;
  final bool enabled;

  @override
  _RenderBodyHit createRenderObject(BuildContext context) =>
      _RenderBodyHit(size, enabled);

  @override
  void updateRenderObject(BuildContext context, _RenderBodyHit render) {
    render
      ..bodySize = size
      ..enabled = enabled;
  }
}

class _RenderBodyHit extends RenderProxyBox {
  _RenderBodyHit(this.bodySize, this.enabled);

  double bodySize;
  bool enabled;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!enabled || !LoloTossable.onBody(position, bodySize)) return false;
    return super.hitTest(result, position: position);
  }
}

/// One cell of a LOLO sprite sheet of [columns] x [rows] cells, drawn in
/// a square of [size] (the same as LoloMascot draws).
class LoloSpriteCell extends StatelessWidget {
  const LoloSpriteCell({
    super.key,
    required this.sheet,
    required this.frame,
    required this.columns,
    required this.rows,
    required this.size,
  });

  final String sheet;
  final int frame;
  final int columns;
  final int rows;
  final double size;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: OverflowBox(
      alignment: LoloMascot.cellAlignment(frame, columns: columns, rows: rows),
      minWidth: size * columns,
      maxWidth: size * columns,
      minHeight: size * rows,
      maxHeight: size * rows,
      child: Image.asset(
        sheet,
        fit: BoxFit.fill,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      ),
    ),
  );
}

/// Three little stars circling LOLO's head while he is dizzy, turned by
/// [time] in seconds.
class LoloDizzyStars extends CustomPainter {
  LoloDizzyStars(this.time);

  final double time;

  static const _colors = [
    Color(0xFF2BFF88),
    Color(0xFFFF6FB5),
    Color(0xFFFFE066),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.2);
    final rx = size.width * 0.3;
    final ry = size.height * 0.07;
    for (var i = 0; i < 3; i++) {
      final a = time * 5 + i * 2 * math.pi / 3;
      final p = c + Offset(math.cos(a) * rx, math.sin(a) * ry);
      // The ones behind his head are smaller.
      final r = size.width * (0.035 + 0.015 * math.sin(a));
      canvas.drawPath(_star(p, r), Paint()..color = _colors[i]);
    }
  }

  Path _star(Offset c, double r) {
    final path = Path();
    for (var i = 0; i < 10; i++) {
      final a = -math.pi / 2 + i * math.pi / 5;
      final d = i.isEven ? r : r * 0.45;
      final p = c + Offset(math.cos(a) * d, math.sin(a) * d);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }

  @override
  bool shouldRepaint(LoloDizzyStars old) => old.time != time;
}
