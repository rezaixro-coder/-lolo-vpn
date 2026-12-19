import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/ui/lolo_mascot.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('a move runs through every cell of its sheet once', () {
    expect(LoloMascot.moveFrameAt(0), 1);
    expect(LoloMascot.moveFrameAt(0.5), 13);
    expect(LoloMascot.moveFrameAt(1), LoloMascot.moveFrames);
    expect(LoloMascot.cellAlignment(0), Alignment.topLeft);
    expect(
      LoloMascot.cellAlignment(LoloMascot.moveFrames),
      Alignment.bottomRight,
    );
  });

  test('connects take turns: clap, heart, jump, roll, then again', () {
    expect(
      [for (var n = 1; n <= 9; n++) LoloMove.forConnect(n)],
      [
        LoloMove.clap,
        LoloMove.heart,
        LoloMove.jump,
        LoloMove.roll,
        LoloMove.clap,
        LoloMove.heart,
        LoloMove.jump,
        LoloMove.roll,
        LoloMove.clap,
      ],
    );
    // Every move has its own sheet.
    expect(LoloMove.values.map((m) => m.sheet).toSet().length, 4);
  });

  Widget mascot(bool connected, {int Function()? countConnect}) =>
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: LoloMascot(connected: connected, countConnect: countConnect),
        ),
      );

  // LOLO rests on his idle frame and plays the next move once as the
  // connection comes up: clap, heart, jump, roll, and round again.
  testWidgets('plays the move of each connect once, then rests', (
    tester,
  ) async {
    AlignmentGeometry cell() =>
        tester.widget<OverflowBox>(find.byType(OverflowBox)).alignment;
    String sheet() =>
        (tester.widget<Image>(find.byType(Image)).image as AssetImage)
            .assetName;

    await tester.pumpWidget(mascot(false));
    expect(cell(), Alignment.topLeft);

    for (final move in [
      LoloMove.clap,
      LoloMove.heart,
      LoloMove.jump,
      LoloMove.roll,
      LoloMove.clap,
    ]) {
      await tester.pumpWidget(mascot(true));
      await tester.pump(const Duration(milliseconds: 500));
      expect(sheet(), move.sheet);
      expect(cell(), isNot(Alignment.topLeft));

      await tester.pump(const Duration(seconds: 1));
      expect(cell(), Alignment.topLeft);

      // Staying connected does not play it again.
      await tester.pumpWidget(mascot(true));
      await tester.pump(const Duration(milliseconds: 500));
      expect(cell(), Alignment.topLeft);

      await tester.pumpWidget(mascot(false));
      await tester.pump(const Duration(milliseconds: 500));
      expect(cell(), Alignment.topLeft);
    }
  });

  // The count comes from the caller, which keeps it across launches.
  testWidgets('continues from the kept count', (tester) async {
    var kept = 2;
    String sheet() =>
        (tester.widget<Image>(find.byType(Image)).image as AssetImage)
            .assetName;

    await tester.pumpWidget(mascot(false, countConnect: () => ++kept));
    await tester.pumpWidget(mascot(true, countConnect: () => ++kept));
    await tester.pump(const Duration(milliseconds: 500));
    expect(kept, 3);
    expect(sheet(), LoloMove.jump.sheet);
    await tester.pump(const Duration(seconds: 1));
  });
}
