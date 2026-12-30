import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_settings.dart';
import '../core/android_core.dart';
import '../l10n/app_localizations.dart';
import 'lolo_mascot.dart';

/// The introduction after the welcome page, on a new install only: three
/// short screens where LOLO says what the app does, each with one of his
/// moves. Skip leaves at once; either way it is not shown again
/// (AppSettings.showOnboarding).
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key, required this.settings});

  final AppSettings settings;

  /// How many screens there are.
  static const pages = 3;

  /// The move LOLO plays as screen [page] (0 to [pages] - 1) shows: a
  /// clap, a heart, a jump.
  static LoloMove moveFor(int page) => LoloMove.forConnect(page + 1);

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _pages = PageController();

  /// The screen LOLO plays his move on; -1 until the first one is drawn,
  /// so the move starts as it shows.
  int _shown = -1;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _shown = 0);
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _finish() => widget.settings.update(showOnboarding: false);

  void _next() {
    if (_page >= OnboardingPage.pages - 1) {
      _finish();
      return;
    }
    final still = MediaQuery.disableAnimationsOf(context);
    if (still) {
      _pages.jumpToPage(_page + 1);
    } else {
      _pages.nextPage(
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    const green = Color(0xFF00E676);
    final screens = [
      (l.onboarding1Title, l.onboarding1Body),
      (l.onboarding2Title, l.onboarding2Body),
      (l.onboarding3Title, l.onboarding3Body),
    ];
    final last = _page == OnboardingPage.pages - 1;
    return Theme(
      data: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: green,
          brightness: Brightness.dark,
        ).copyWith(primary: green, onPrimary: Colors.black),
        fontFamily: theme.textTheme.bodyMedium?.fontFamily,
      ),
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          return Scaffold(
            body: DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF0A1A10), Colors.black],
                ),
              ),
              child: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(
                      children: [
                        Align(
                          alignment: AlignmentDirectional.topEnd,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 200),
                              opacity: last ? 0 : 1,
                              child: TextButton(
                                onPressed: last ? null : _finish,
                                child: Text(l.onboardingSkip),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: PageView(
                            controller: _pages,
                            onPageChanged: (i) => setState(() {
                              _page = i;
                              _shown = i;
                            }),
                            children: [
                              for (var i = 0; i < screens.length; i++)
                                _Screen(
                                  move: OnboardingPage.moveFor(i),
                                  playing: _shown == i,
                                  title: screens[i].$1,
                                  body: screens[i].$2,
                                ),
                            ],
                          ),
                        ),
                        _Dots(count: OnboardingPage.pages, current: _page),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                          child: FilledButton(
                            // A TV's remote starts on the button.
                            autofocus: Platform.isAndroid && AndroidCore.isTv,
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(50),
                              textStyle: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: _next,
                            child: Text(
                              last ? l.onboardingDone : l.onboardingNext,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One screen: LOLO playing [move] as it shows, a title and a line.
class _Screen extends StatelessWidget {
  const _Screen({
    required this.move,
    required this.playing,
    required this.title,
    required this.body,
  });

  final LoloMove move;
  final bool playing;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF00E676).withValues(alpha: 0.22),
                      const Color(0xFF00E676).withValues(alpha: 0),
                    ],
                  ),
                ),
                padding: const EdgeInsets.all(18),
                child: LoloMascot(
                  connected: playing,
                  size: box.maxHeight < 420 ? 120 : 180,
                  // Each screen its own move, whatever the count says.
                  countConnect: () => LoloMove.values.indexOf(move) + 1,
                ),
              ),
              const SizedBox(height: 24),
              Text(
                title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: const Color(0xFF8FB89C),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Which screen shows: a dot each, the current one long and green.
class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.current});

  final int count;
  final int current;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      for (var i = 0; i < count; i++)
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          margin: const EdgeInsets.symmetric(horizontal: 4),
          width: i == current ? 22 : 8,
          height: 8,
          decoration: BoxDecoration(
            color: i == current
                ? const Color(0xFF00E676)
                : Colors.white.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(4),
          ),
        ),
    ],
  );
}
