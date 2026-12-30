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

/// How LOLO looks while he rests between moves: awake and happy on his
/// idle pose, asleep while the VPN is off, worried after a connect failed.
/// The two moods have a sheet of their own (art/mascot, MASCOT_MOOD): 2 x 2
/// cells, sleepy's two stills on the first row, worried's on the second;
/// the first of each is the pose he keeps, the second the one he comes
/// from as the mood begins (a breath in, a lean).
enum LoloMood {
  happy(-1),
  sleepy(0),
  worried(2);

  const LoloMood(this.cell);

  /// The mood's resting cell in [sheet]; -1 for the move sheets' idle pose.
  final int cell;

  static const sheet = 'assets/mascot/lolo_moods.png';
  static const columns = 2;
  static const rows = 2;

  /// The mood for the switch's state: worried when the last connect
  /// failed (or the connection has an error), asleep while off, happy
  /// while connecting or connected.
  static LoloMood forState({required bool on, required bool failed}) =>
      failed ? worried : (on ? happy : sleepy);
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
    this.mood = LoloMood.happy,
  });

  /// How he looks while no move plays.
  final LoloMood mood;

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
  static Alignment cellAlignment(
    int frame, {
    int columns = columns,
    int rows = rows,
  }) => Alignment(
    -1 + 2 * (frame % columns) / (columns - 1),
    -1 + 2 * (frame ~/ columns) / (rows - 1),
  );

  /// How long a mood takes to settle on his resting pose.
  static const moodDuration = Duration(milliseconds: 900);

  @override
  State<LoloMascot> createState() => _LoloMascotState();
}

class _LoloMascotState extends State<LoloMascot> with TickerProviderStateMixin {
  late final AnimationController _move = AnimationController(
    vsync: this,
    duration: LoloMascot.moveDuration,
  );

  /// A new mood settling: from its second still to its resting one. It
  /// runs once per change and then stops, so a resting LOLO animates
  /// nothing.
  late final AnimationController _moodIn = AnimationController(
    vsync: this,
    duration: LoloMascot.moodDuration,
    value: 1,
  );

  /// The move playing, or the last one played: its cell 0 is the idle
  /// pose, so the sheet stays while he rests.
  LoloMove _current = LoloMove.clap;
  int _connects = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_moodPlayedOnce) return;
    _moodPlayedOnce = true;
    _settleMood();
  }

  bool _moodPlayedOnce = false;

  void _settleMood() {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.mood == LoloMood.happy || still) {
      _moodIn.value = 1;
    } else {
      _moodIn.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(LoloMascot old) {
    super.didUpdateWidget(old);
    if (widget.mood != old.mood) _settleMood();
    if (widget.connected && !old.connected) {
      final count = widget.countConnect?.call() ?? ++_connects;
      _current = LoloMove.forConnect(count);
      _move.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _move.dispose();
    _moodIn.dispose();
    super.dispose();
  }

  /// One cell of a sprite sheet of [columns] x [rows] cells.
  Widget _cell(String sheet, int frame, int columns, int rows) {
    final size = widget.size;
    return ClipRect(
      child: OverflowBox(
        alignment: LoloMascot.cellAlignment(
          frame,
          columns: columns,
          rows: rows,
        ),
        minWidth: size * columns,
        maxWidth: size * columns,
        minHeight: size * rows,
        maxHeight: size * rows,
        // Kept while a new move's sheet loads: every sheet has
        // the same layout, so the old one's cell stands in.
        child: Image.asset(
          sheet,
          fit: BoxFit.fill,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final mood = widget.mood;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          // A new mood fades in over the last one.
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 350),
            child: KeyedSubtree(
              key: ValueKey(mood),
              child: AnimatedBuilder(
                animation: Listenable.merge([_move, _moodIn]),
                builder: (context, child) {
                  if (_move.isAnimating || mood == LoloMood.happy) {
                    final frame = _move.isAnimating
                        ? LoloMascot.moveFrameAt(_move.value)
                        : 0;
                    return _cell(
                      _current.sheet,
                      frame,
                      LoloMascot.columns,
                      LoloMascot.rows,
                    );
                  }
                  final rest = _cell(
                    LoloMood.sheet,
                    mood.cell,
                    LoloMood.columns,
                    LoloMood.rows,
                  );
                  if (!_moodIn.isAnimating) return rest;
                  // Settling: the second still fades into the resting one.
                  final t = Curves.easeInOut.transform(_moodIn.value);
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      rest,
                      Opacity(
                        opacity: 1 - t,
                        child: _cell(
                          LoloMood.sheet,
                          mood.cell + 1,
                          LoloMood.columns,
                          LoloMood.rows,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
