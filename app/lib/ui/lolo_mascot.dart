import 'package:material_ui/material_ui.dart';

/// LOLO, the app's mascot (made in Blender, art/mascot): a round black
/// buddy with green eyes that stands beside the switch and claps once when
/// the connection comes up.
///
/// Its frames are one sprite sheet, [sheet]: cell 0 is the idle pose and
/// cells 1 to [clapFrames] the clap, read left to right, top to bottom.
class LoloMascot extends StatefulWidget {
  const LoloMascot({super.key, required this.connected, this.size = 96});

  /// Whether the connection is up; turning true plays the clap.
  final bool connected;

  /// The square the mascot is drawn in.
  final double size;

  static const sheet = 'assets/mascot/lolo_clap.png';
  static const columns = 5;
  static const rows = 5;
  static const clapFrames = 24;
  static const clapDuration = Duration(milliseconds: 1000);

  /// The sheet's cell shown [t] (0 to 1) into the clap.
  static int clapFrameAt(double t) {
    final i = (t * clapFrames).floor();
    return 1 + (i < 0 ? 0 : (i >= clapFrames ? clapFrames - 1 : i));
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
  late final AnimationController _clap = AnimationController(
    vsync: this,
    duration: LoloMascot.clapDuration,
  );

  @override
  void didUpdateWidget(LoloMascot old) {
    super.didUpdateWidget(old);
    if (widget.connected && !old.connected) _clap.forward(from: 0);
  }

  @override
  void dispose() {
    _clap.dispose();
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
            animation: _clap,
            builder: (context, child) {
              final frame = _clap.isAnimating
                  ? LoloMascot.clapFrameAt(_clap.value)
                  : 0;
              return ClipRect(
                child: OverflowBox(
                  alignment: LoloMascot.cellAlignment(frame),
                  minWidth: size * LoloMascot.columns,
                  maxWidth: size * LoloMascot.columns,
                  minHeight: size * LoloMascot.rows,
                  maxHeight: size * LoloMascot.rows,
                  child: child,
                ),
              );
            },
            child: Image.asset(
              LoloMascot.sheet,
              fit: BoxFit.fill,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
      ),
    );
  }
}
