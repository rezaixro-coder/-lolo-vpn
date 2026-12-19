import 'package:material_ui/material_ui.dart';

/// LOLO's four moves on a connect, each one second sprite sheet made in
/// Blender (art/mascot): cell 0 is the idle pose and cells 1 to
/// [LoloMascot.moveFrames] the move, read left to right, top to bottom.
enum LoloMove {
  /// Three claps with a happy bounce.
  clap('assets/mascot/lolo_clap.png'),

  /// Blows a pink heart that floats up and fades.
  heart('assets/mascot/lolo_heart.png'),

  /// Three hops up and down.
  jump('assets/mascot/lolo_jump.png'),

  /// A full roll, landing back in the idle pose.
  roll('assets/mascot/lolo_roll.png');

  const LoloMove(this.sheet);

  final String sheet;

  /// The move for the [count]th connect (1 is the first): clap, heart,
  /// jump, roll, then the same again.
  static LoloMove forConnect(int count) =>
      values[(count < 1 ? 0 : count - 1) % values.length];
}

/// LOLO, the app's mascot (made in Blender, art/mascot): a round black
/// buddy with green eyes and a pink bow that stands beside the switch and
/// plays one move when the connection comes up, in turn a clap, a heart,
/// a jump and a roll. Between moves he rests on his idle pose.
class LoloMascot extends StatefulWidget {
  const LoloMascot({
    super.key,
    required this.connected,
    this.size = 132,
    this.countConnect,
  });

  /// Whether the connection is up; turning true plays the next move.
  final bool connected;

  /// The square the mascot is drawn in.
  final double size;

  /// Counts one more connect and returns the count so far (1 the first
  /// time), kept across launches by the caller (AppSettings.countConnect).
  /// Without it the mascot counts for as long as it is shown.
  final int Function()? countConnect;

  static const columns = 5;
  static const rows = 5;
  static const moveFrames = 24;
  static const moveDuration = Duration(milliseconds: 1000);

  /// The sheet's cell shown [t] (0 to 1) into a move.
  static int moveFrameAt(double t) {
    final i = (t * moveFrames).floor();
    return 1 + (i < 0 ? 0 : (i >= moveFrames ? moveFrames - 1 : i));
  }

  /// Where [frame]'s cell is in the sheet, as an alignment of the sheet
  /// within the cell.
  static Alignment cellAlignment(int frame) => Alignment(
    -1 + 2 * (frame % columns) / (columns - 1),
    -1 + 2 * (frame ~/ columns) / (rows - 1),
  );

  @override
  State<LoloMascot> createState() => _LoloMascotState();
}

class _LoloMascotState extends State<LoloMascot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _move = AnimationController(
    vsync: this,
    duration: LoloMascot.moveDuration,
  );

  /// The move playing, or the last one played: its cell 0 is the idle
  /// pose, so the sheet stays while he rests.
  LoloMove _current = LoloMove.clap;
  int _connects = 0;

  @override
  void didUpdateWidget(LoloMascot old) {
    super.didUpdateWidget(old);
    if (widget.connected && !old.connected) {
      final count = widget.countConnect?.call() ?? ++_connects;
      _current = LoloMove.forConnect(count);
      _move.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _move.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: AnimatedBuilder(
            animation: _move,
            builder: (context, child) {
              final frame = _move.isAnimating
                  ? LoloMascot.moveFrameAt(_move.value)
                  : 0;
              return ClipRect(
                child: OverflowBox(
                  alignment: LoloMascot.cellAlignment(frame),
                  minWidth: size * LoloMascot.columns,
                  maxWidth: size * LoloMascot.columns,
                  minHeight: size * LoloMascot.rows,
                  maxHeight: size * LoloMascot.rows,
                  // Kept while a new move's sheet loads: every sheet has
                  // the same layout, so the old one's cell stands in.
                  child: Image.asset(
                    _current.sheet,
                    fit: BoxFit.fill,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
