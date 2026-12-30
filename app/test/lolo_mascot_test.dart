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

  test('the mood follows the switch: asleep off, worried on a failure', () {
    expect(LoloMood.forState(on: false, failed: false), LoloMood.sleepy);
    expect(LoloMood.forState(on: true, failed: false), LoloMood.happy);
    expect(LoloMood.forState(on: true, failed: true), LoloMood.worried);
    expect(LoloMood.forState(on: false, failed: true), LoloMood.worried);
    // Each mood rests on the first still of its row in the 2 x 2 sheet.
    expect(LoloMood.sleepy.cell, 0);
    expect(LoloMood.worried.cell, 2);
    expect(
      LoloMascot.cellAlignment(3, columns: 2, rows: 2),
      Alignment.bottomRight,
    );
  });

  Widget moody(bool connected, LoloMood mood) => MediaQuery(
    data: const MediaQueryData(),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: LoloMascot(connected: connected, mood: mood),
      ),
    ),
  );

  String sheetOf(WidgetTester tester) =>
      (tester.widget<Image>(find.byType(Image).last).image as AssetImage)
          .assetName;

  testWidgets('a mood settles on its still, then animates nothing', (
    tester,
  ) async {
    await tester.pumpWidget(moody(false, LoloMood.sleepy));
    // Settling: the breath fades into the resting still.
    expect(find.byType(Image), findsNWidgets(2));
    await tester.pump(LoloMascot.moodDuration);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(Image), findsOneWidget);
    expect(sheetOf(tester), LoloMood.sheet);
    expect(
      tester.widget<OverflowBox>(find.byType(OverflowBox)).alignment,
      Alignment.topLeft,
    );
    expect(tester.binding.hasScheduledFrame, isFalse);

    // A failure: worried, on the sheet's second row.
    await tester.pumpWidget(moody(false, LoloMood.worried));
    await tester.pumpAndSettle();
    expect(
      tester.widget<OverflowBox>(find.byType(OverflowBox)).alignment,
      Alignment.bottomLeft,
    );

    // Connecting wakes him and the connect plays his move.
    await tester.pumpWidget(moody(true, LoloMood.happy));
    await tester.pump(const Duration(milliseconds: 500));
    expect(sheetOf(tester), LoloMove.clap.sheet);
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('with motion off a mood shows its still at once', (tester) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: const Center(
            child: LoloMascot(connected: false, mood: LoloMood.sleepy),
          ),
        ),
      ),
    );
    expect(find.byType(Image), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
