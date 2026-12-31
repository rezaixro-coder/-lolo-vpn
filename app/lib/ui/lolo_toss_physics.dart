import 'dart:math' as math;

/// The side of the screen LOLO hit.
enum LoloTossSurface {
  floor(0, 1),
  ceiling(0, -1),
  left(-1, 0),
  right(1, 0);

  const LoloTossSurface(this.normalX, this.normalY);

  /// The way from LOLO's middle to the surface he hit, one pixel long.
  final double normalX;
  final double normalY;
}

/// One bounce: the surface and how fast LOLO hit it, in pixels a second.
class LoloTossImpact {
  const LoloTossImpact(this.surface, this.speed);

  final LoloTossSurface surface;
  final double speed;

  /// Hard enough for a dizzy face and a haptic tick.
  bool get hard => speed >= LoloTossPhysics.hardImpact;

  @override
  String toString() => 'LoloTossImpact(${surface.name}, $speed)';
}

/// The walls LOLO bounces off: the screen less its system bars, in the
/// same pixels as [LoloTossPhysics.x] and [LoloTossPhysics.y].
class LoloTossBounds {
  const LoloTossBounds(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;
}

/// LOLO thrown about the screen: a round body of [radius] that the
/// finger (or the mouse) holds and flings, that gravity pulls down, that
/// bounces off the walls, the ceiling and the floor losing some speed each
/// time, squashes on impact and springs back, tumbles while it flies and
/// rolls to a stop on the floor, standing up again once it rests.
///
/// Plain Dart with no widgets, so the tests can step it frame by frame;
/// the screen (LoloTossable) only reads [x], [y], [angle] and [squash].
class LoloTossPhysics {
  LoloTossPhysics({required this.radius, this.x = 0, this.y = 0});

  /// Pixels a second, every second.
  static const gravity = 2600.0;

  /// The share of speed a bounce keeps, off the floor and off a wall.
  static const floorBounce = 0.5;
  static const wallBounce = 0.62;

  /// The fastest fling, pixels a second, so one flick cannot send him
  /// through a wall in a single frame.
  static const maxSpeed = 4200.0;

  /// A bounce at least this fast makes him dizzy and ticks the phone.
  static const hardImpact = 1100.0;

  /// Slower bounces off the floor stop the bouncing: he lands.
  static const landSpeed = 140.0;

  /// Below this he has come to rest on the floor.
  static const restSpeed = 18.0;

  /// The step the motion is worked out in, however long a frame is: small
  /// enough that a fast fling still meets the walls.
  static const substep = 1 / 240;

  /// How far a bounce at [maxSpeed] squashes him, as a share of his size.
  static const maxSquash = 0.3;

  final double radius;

  /// Where his middle is and how fast it moves, pixels and pixels a second.
  double x;
  double y;
  double vx = 0;
  double vy = 0;

  /// How far he has turned, radians, clockwise; and how fast it turns.
  double angle = 0;
  double spin = 0;

  /// How squashed he is along [squashSurface]'s normal: 0.2 is a fifth
  /// flatter that way (and a little wider across); below 0 he stretches as
  /// he springs back.
  double squash = 0;
  double squashSpeed = 0;
  LoloTossSurface squashSurface = LoloTossSurface.floor;

  /// Standing on the floor with no bounce left: he rolls and slows.
  bool onFloor = false;

  /// On the floor and still.
  bool get resting => onFloor && vx.abs() < restSpeed && vy.abs() < restSpeed;

  /// Moves him to where the finger holds him; while held, gravity waits.
  void hold(double toX, double toY, LoloTossBounds bounds) {
    x = toX.clamp(
      bounds.left + radius,
      math.max(bounds.left + radius, bounds.right - radius),
    );
    y = toY.clamp(
      bounds.top + radius,
      math.max(bounds.top + radius, bounds.bottom - radius),
    );
    vx = 0;
    vy = 0;
    onFloor = false;
  }

  /// Lets go at [velocityX], [velocityY] pixels a second (capped at
  /// [maxSpeed]); he spins the way he was thrown.
  void fling(double velocityX, double velocityY) {
    var sx = velocityX;
    var sy = velocityY;
    final speed = math.sqrt(sx * sx + sy * sy);
    if (speed > maxSpeed) {
      sx *= maxSpeed / speed;
      sy *= maxSpeed / speed;
    }
    vx = sx;
    vy = sy;
    spin = sx / radius * 0.55;
    onFloor = false;
  }

  /// Moves [seconds] on and returns the bounces on the way, the fastest
  /// first when two land in one step.
  List<LoloTossImpact> step(double seconds, LoloTossBounds bounds) {
    final impacts = <LoloTossImpact>[];
    var left = seconds;
    while (left > 1e-9) {
      final dt = math.min(substep, left);
      left -= dt;
      _move(dt, bounds, impacts);
      _spring(dt);
    }
    return impacts;
  }

  /// Only the squash springing back, for a frame he is held or hops.
  void relax(double seconds) {
    var left = seconds;
    while (left > 1e-9) {
      final dt = math.min(substep, left);
      left -= dt;
      _spring(dt);
    }
  }

  /// Squashes him against [surface] as if he hit it at [speed].
  void squashAgainst(LoloTossSurface surface, double speed) {
    if (speed < landSpeed) return;
    final amount = (speed / maxSpeed * maxSquash).clamp(0.0, maxSquash);
    if (amount < squash.abs() && surface == squashSurface) return;
    squashSurface = surface;
    squash = amount;
    squashSpeed = 0;
  }

  void _move(double dt, LoloTossBounds b, List<LoloTossImpact> impacts) {
    final floor = b.bottom - radius;
    if (!onFloor) vy += gravity * dt;
    // A little air drag, so a long flight slows down.
    final drag = math.exp(-0.12 * dt);
    vx *= drag;
    x += vx * dt;
    y += vy * dt;

    if (y >= floor) {
      y = floor;
      if (!onFloor && vy > 0) {
        final hit = vy;
        _impact(impacts, LoloTossSurface.floor, hit);
        if (hit < landSpeed) {
          vy = 0;
          onFloor = true;
        } else {
          vy = -hit * floorBounce;
        }
        // The floor grips him: he loses some sideways speed and rolls.
        vx *= 0.82;
        spin = vx / radius;
      }
    }
    final ceiling = b.top + radius;
    if (y < ceiling) {
      y = ceiling;
      if (vy < 0) {
        _impact(impacts, LoloTossSurface.ceiling, -vy);
        vy = -vy * wallBounce;
      }
    }
    final wallLeft = b.left + radius;
    final wallRight = math.max(wallLeft, b.right - radius);
    if (x < wallLeft) {
      x = wallLeft;
      if (vx < 0) {
        _impact(impacts, LoloTossSurface.left, -vx);
        vx = -vx * wallBounce;
        spin = -spin * 0.6;
      }
    } else if (x > wallRight) {
      x = wallRight;
      if (vx > 0) {
        _impact(impacts, LoloTossSurface.right, vx);
        vx = -vx * wallBounce;
        spin = -spin * 0.6;
      }
    }

    if (onFloor) {
      vy = 0;
      y = floor;
      // Rolling friction, then rolling without slipping.
      vx *= math.exp(-3.2 * dt);
      if (vx.abs() < restSpeed) vx = 0;
      spin = vx / radius;
    } else {
      spin *= math.exp(-0.25 * dt);
    }
    angle += spin * dt;
    if (resting) {
      // Standing up again: the nearest upright turn.
      final upright = (angle / (2 * math.pi)).roundToDouble() * 2 * math.pi;
      angle += (upright - angle) * math.min(1.0, dt * 9);
      if ((upright - angle).abs() < 1e-3) angle = upright;
    }
  }

  void _impact(List<LoloTossImpact> impacts, LoloTossSurface s, double speed) {
    impacts.add(LoloTossImpact(s, speed));
    squashAgainst(s, speed);
  }

  /// A soft spring: the squash wobbles once or twice and settles.
  void _spring(double dt) {
    const stiffness = 1100.0;
    const damping = 20.0;
    squashSpeed += (-stiffness * squash - damping * squashSpeed) * dt;
    squash += squashSpeed * dt;
    if (squash.abs() < 1e-4 && squashSpeed.abs() < 1e-3) {
      squash = 0;
      squashSpeed = 0;
    }
  }
}

/// LOLO walking home in hops: from where he rests to where he stands by
/// the switch, in hops of at most [maxHop] pixels, each [hopSeconds] long
/// and [height] high (higher when home is up the screen).
class LoloHopPath {
  LoloHopPath({
    required this.fromX,
    required this.fromY,
    required this.toX,
    required this.toY,
    this.maxHop = 120,
    this.hopSeconds = 0.34,
    this.height = 42,
  }) : hops = math.max(
         1,
         (math.sqrt(
                   (toX - fromX) * (toX - fromX) +
                       (toY - fromY) * (toY - fromY),
                 ) /
                 maxHop)
             .ceil(),
       );

  final double fromX;
  final double fromY;
  final double toX;
  final double toY;
  final double maxHop;
  final double hopSeconds;
  final double height;

  /// How many hops the way takes.
  final int hops;

  double get seconds => hops * hopSeconds;

  /// The hop [t] seconds in (0 the first), [hops] once he is home.
  int hopAt(double t) => (t / hopSeconds).floor().clamp(0, hops);

  /// How far through its hop he is [t] seconds in, 0 to 1.
  double hopProgress(double t) {
    if (t >= seconds) return 1;
    final p = t / hopSeconds;
    return p - p.floorToDouble();
  }

  /// Where his middle is [t] seconds in: along the straight way, lifted
  /// in an arc during each hop.
  (double, double) at(double t) {
    final k = (t / seconds).clamp(0.0, 1.0);
    final lift = t >= seconds ? 0.0 : math.sin(math.pi * hopProgress(t));
    final rise = math.max(0.0, fromY - toY) / hops;
    return (
      fromX + (toX - fromX) * k,
      fromY + (toY - fromY) * k - lift * (height + rise * 0.6),
    );
  }
}
