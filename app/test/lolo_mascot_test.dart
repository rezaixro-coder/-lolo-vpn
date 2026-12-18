import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/ui/lolo_mascot.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('the clap runs through every cell of the sheet once', () {
    expect(LoloMascot.clapFrameAt(0), 1);
    expect(LoloMascot.clapFrameAt(0.5), 13);
    expect(LoloMascot.clapFrameAt(1), LoloMascot.clapFrames);
    expect(LoloMascot.cellAlignment(0), Alignment.topLeft);
    expect(
      LoloMascot.cellAlignment(LoloMascot.clapFrames),
      Alignment.bottomRight,
    );
  });

  // LOLO rests on his idle frame and claps once as the connection comes up.
  testWidgets('claps once when the connection comes up, then rests', (
    tester,
  ) async {
    Widget mascot(bool connected) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: LoloMascot(connected: connected)),
    );
    AlignmentGeometry cell() =>
        tester.widget<OverflowBox>(find.byType(OverflowBox)).alignment;

    await tester.pumpWidget(mascot(false));
    expect(cell(), Alignment.topLeft);

    await tester.pumpWidget(mascot(true));
    await tester.pump(const Duration(milliseconds: 500));
    expect(cell(), isNot(Alignment.topLeft));

    await tester.pump(const Duration(seconds: 1));
    expect(cell(), Alignment.topLeft);

    // Staying connected does not clap again.
    await tester.pumpWidget(mascot(true));
    await tester.pump(const Duration(milliseconds: 500));
    expect(cell(), Alignment.topLeft);
  });
}
