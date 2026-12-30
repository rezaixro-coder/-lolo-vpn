import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/core_controller.dart';
import '../core/models.dart';

/// What the home's live figures are drawn from, kept for as long as the
/// app runs (not only while the home is shown): the speeds of about the
/// last minute and the data carried since the connection came up.
///
/// The core counts the proxy's traffic since the proxy started
/// (`status.traffic`); the session starts from the count seen as the
/// connection comes up. A count that falls (the proxy started again)
/// carries what was counted before it, so the session never goes back.
class SessionStats {
  /// The speeds kept for the sparkline, oldest first: about a minute at
  /// the status's pace.
  static const samples = 30;

  final down = <int>[];
  final up = <int>[];

  bool _active = false;
  int _base = 0;
  int _last = 0;
  int _carried = 0;

  /// When the session started; null before the first connect.
  DateTime? startedAt;

  /// The connection is up and counted.
  bool get active => _active;

  /// The data sent and received since the connection came up; the last
  /// session's while off, until the next connect.
  int get sessionBytes => _carried + _last - _base;

  /// The fastest speed in the sparkline (download or upload), at least 1.
  int get peak => math.max(1, [...down, ...up].fold(0, math.max));

  /// Notes one status: [traffic] its counts, [connected] whether the
  /// connection is up.
  void note(Traffic? traffic, {required bool connected, DateTime? now}) {
    if (traffic == null) return;
    final total = traffic.up + traffic.down;
    if (connected && !_active) {
      _active = true;
      _base = total;
      _last = total;
      _carried = 0;
      startedAt = now ?? DateTime.now();
      down.clear();
      up.clear();
    } else if (!connected) {
      _active = false;
      return;
    }
    if (total < _last) {
      // The proxy started again and counts from zero.
      _carried += _last - _base;
      _base = 0;
    }
    _last = total;
    down.add(traffic.downRate);
    up.add(traffic.upRate);
    if (down.length > samples) {
      down.removeAt(0);
      up.removeAt(0);
    }
  }

  static final _byCore = Expando<SessionStats>('SessionStats');

  /// The stats of [core], noted from every status it reads from the first
  /// call on.
  static SessionStats of(CoreController core) {
    final known = _byCore[core];
    if (known != null) return known;
    final stats = SessionStats();
    _byCore[core] = stats;
    Traffic? seen;
    void listen() {
      final status = core.status;
      final traffic = status?.traffic;
      // A new status brings new figures; a notice for anything else does
      // not.
      if (status == null || traffic == null || identical(traffic, seen)) {
        return;
      }
      seen = traffic;
      stats.note(
        traffic,
        connected: status.proxyOn && status.state.phase == Phase.running,
      );
    }

    core.addListener(listen);
    listen();
    return stats;
  }
}

/// How many of four bars a real delay of [ms] fills, like a phone's
/// signal: 4 under 150 ms, 3 under 300, 2 under 600 (twice that through
/// WARP, which is slower), 1 for any answer, 0 for none.
int pingBars(int ms, {bool throughWarp = false}) {
  if (ms <= 0) return 0;
  final k = throughWarp ? 2 : 1;
  if (ms < 150 * k) return 4;
  if (ms < 300 * k) return 3;
  if (ms < 600 * k) return 2;
  return 1;
}

/// Four rising bars, [filled] of them in [color], the rest faint.
class PingBars extends StatelessWidget {
  const PingBars({
    super.key,
    required this.filled,
    required this.color,
    this.height = 14,
  });

  final int filled;
  final Color color;
  final double height;

  @override
  Widget build(BuildContext context) {
    final faint = Theme.of(context).colorScheme.onSurface
        .withValues(alpha: 0.15);
    return SizedBox(
      height: height,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 4; i++) ...[
            if (i > 0) SizedBox(width: height * 0.14),
            AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              width: height * 0.22,
              height: height * (0.34 + 0.22 * i),
              decoration: BoxDecoration(
                color: i < filled ? color : faint,
                borderRadius: BorderRadius.circular(height * 0.1),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The last minute's speeds: download as a soft filled curve, upload as a
/// thin line over it, newest on the right, both on one scale.
class Sparkline extends CustomPainter {
  Sparkline({
    required this.down,
    required this.up,
    required this.downColor,
    required this.upColor,
    required this.baseline,
    this.samples = SessionStats.samples,
  });

  final List<int> down;
  final List<int> up;
  final Color downColor;
  final Color upColor;
  final Color baseline;
  final int samples;

  /// The points of [values] in [size], newest at the right edge, scaled to
  /// [peak].
  @visibleForTesting
  static List<Offset> points(List<int> values, Size size, int peak, int n) {
    final step = size.width / math.max(1, n - 1);
    final start = size.width - step * (values.length - 1);
    return [
      for (var i = 0; i < values.length; i++)
        Offset(
          start + step * i,
          size.height - size.height * (values[i] / math.max(1, peak)),
        ),
    ];
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      Paint()
        ..color = baseline
        ..strokeWidth = 1,
    );
    if (down.length < 2) return;
    final peak = math.max(1, [...down, ...up].fold(0, math.max));
    Path line(List<Offset> pts) {
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (var i = 1; i < pts.length; i++) {
        final a = pts[i - 1], b = pts[i];
        final mx = (a.dx + b.dx) / 2;
        path.cubicTo(mx, a.dy, mx, b.dy, b.dx, b.dy);
      }
      return path;
    }

    final d = points(down, size, peak, samples);
    final dl = line(d);
    final fill = Path.from(dl)
      ..lineTo(d.last.dx, size.height)
      ..lineTo(d.first.dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            downColor.withValues(alpha: 0.35),
            downColor.withValues(alpha: 0),
          ],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      dl,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..color = downColor,
    );
    if (up.length >= 2) {
      canvas.drawPath(
        line(points(up, size, peak, samples)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round
          ..color = upColor,
      );
    }
  }

  @override
  bool shouldRepaint(Sparkline old) =>
      old.downColor != downColor ||
      old.upColor != upColor ||
      old.baseline != baseline ||
      !_same(old.down, down) ||
      !_same(old.up, up);

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
