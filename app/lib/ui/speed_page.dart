import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../core/core_controller.dart';
import '../core/models.dart';
import '../l10n/app_localizations.dart';
import 'format.dart';
import 'widgets.dart';

/// A speed in bits per second as megabits ("94.2", "312"): one decimal
/// under 100, none above; "–" for no figure.
String formatMbps(int bitsPerSecond) {
  if (bitsPerSecond <= 0) return '–';
  final mbps = bitsPerSecond / 1e6;
  return mbps >= 100 ? mbps.round().toString() : mbps.toStringAsFixed(1);
}

/// What a finished test that failed says: its [Failure] code in the user's
/// words, or the core's own words when it gave no code.
String speedTestErrorText(AppLocalizations l, SpeedTestResult r) {
  if (r.errorCode.isNotEmpty) return failureCodeText(l, r.errorCode);
  return r.error.isNotEmpty ? r.error : l.speedTestFailed;
}

/// Why the core would not start a test: one is running already, or the
/// connection is not up (409); otherwise the core's own words.
String speedTestRefusalText(AppLocalizations l, CoreApiException e) {
  if (e.message.contains('already running')) return l.speedTestBusy;
  if (e.statusCode == 409) return l.speedTestNeedsConnection;
  return e.message;
}

/// The speed test as the settings show it: read from [core], which must
/// be connected for the test to run.
class SpeedTestView extends StatelessWidget {
  const SpeedTestView({super.key, required this.core});

  final CoreController core;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: core,
    builder: (context, _) {
      final status = core.status;
      return SpeedTestPanel(
        connected:
            status != null &&
            status.proxyOn &&
            status.state.phase == Phase.running,
        run: () => core.call((api) => api.speedTest()),
        loadLast: () => core.call((api) => api.speedTestState()),
      );
    },
  );
}

/// The speed test: a round button that starts it, then the delay, how
/// much it varies, and the speeds down and up, with the data it uses.
class SpeedTestPanel extends StatefulWidget {
  const SpeedTestPanel({
    super.key,
    required this.connected,
    required this.run,
    this.loadLast,
  });

  /// The connection is up; the test runs only through it.
  final bool connected;

  /// Runs one test (the core's POST /api/speedtest).
  final Future<SpeedTestResult> Function() run;

  /// Reads the last test, shown until a new one finishes.
  final Future<SpeedTestState> Function()? loadLast;

  @override
  State<SpeedTestPanel> createState() => _SpeedTestPanelState();
}

class _SpeedTestPanelState extends State<SpeedTestPanel> {
  SpeedTestResult? _result;
  bool _running = false;

  /// A test the core could not start (not connected, one already running,
  /// no answer in time).
  String? _problem;

  @override
  void initState() {
    super.initState();
    _readLast();
  }

  Future<void> _readLast() async {
    final load = widget.loadLast;
    if (load == null) return;
    try {
      final state = await load();
      if (!mounted || _result != null) return;
      setState(() {
        _result = state.last;
        _running = state.running;
      });
      // Another window started one: show its result when it ends.
      if (state.running) {
        await Future<void>.delayed(const Duration(seconds: 3));
        if (mounted) await _readLast();
      }
    } on Object {
      // No last test to show; the button still works.
    }
  }

  Future<void> _start() async {
    final l = AppLocalizations.of(context);
    setState(() {
      _running = true;
      _problem = null;
    });
    try {
      final result = await widget.run();
      if (mounted) setState(() => _result = result);
    } on CoreApiException catch (e) {
      if (mounted) setState(() => _problem = speedTestRefusalText(l, e));
    } on CoreUnavailable {
      if (mounted) setState(() => _problem = l.speedTestFailed);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    final result = _result;
    final failed = result != null && !result.ok;
    final canStart = widget.connected && !_running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l.speedTestHint,
          style: theme.textTheme.bodyMedium?.copyWith(color: muted),
        ),
        const SizedBox(height: 20),
        Center(
          child: _StartButton(
            running: _running,
            label: _running
                ? l.speedTestRunning
                : result == null
                ? l.speedTestStart
                : l.speedTestAgain,
            onPressed: canStart ? _start : null,
          ),
        ),
        if (!widget.connected && !_running) ...[
          const SizedBox(height: 12),
          Text(
            l.speedTestNeedsConnection,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ],
        if (_problem != null || failed) ...[
          const SizedBox(height: 12),
          Text(
            _problem ?? speedTestErrorText(l, result!),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
          ),
        ],
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, box) {
            final tiles = [
              _Figure(
                icon: Icons.arrow_downward_rounded,
                label: l.speedTestDownload,
                value: formatMbps(result?.downloadBps ?? 0),
                unit: 'Mbps',
                accent: true,
              ),
              _Figure(
                icon: Icons.arrow_upward_rounded,
                label: l.speedTestUpload,
                value: formatMbps(result?.uploadBps ?? 0),
                unit: 'Mbps',
                accent: true,
              ),
              _Figure(
                icon: Icons.network_ping_rounded,
                label: l.speedTestLatency,
                value: (result?.latencyMs ?? 0) > 0
                    ? '${result!.latencyMs}'
                    : '–',
                unit: 'ms',
              ),
              _Figure(
                icon: Icons.ssid_chart_rounded,
                label: l.speedTestJitter,
                value: (result?.latencyMs ?? 0) > 0
                    ? '${result!.jitterMs}'
                    : '–',
                unit: 'ms',
              ),
            ];
            // Four in a row when there is room, two by two otherwise.
            final perRow = box.maxWidth >= 560 ? 4 : 2;
            const gap = 12.0;
            final width = (box.maxWidth - gap * (perRow - 1)) / perRow;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final t in tiles) SizedBox(width: width, child: t),
              ],
            );
          },
        ),
        if (result != null && result.ok) ...[
          const SizedBox(height: 12),
          Text(
            l.speedTestDetails(
              result.transport.isEmpty ? '–' : result.transport.toUpperCase(),
              formatBytes(result.bytesUsed),
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: muted),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.data_usage_rounded, size: 16, color: muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l.speedTestDataNote,
                style: theme.textTheme.bodySmall?.copyWith(color: muted),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// The round green button that starts the test; a ring turns round it
/// while the test runs.
class _StartButton extends StatelessWidget {
  const _StartButton({
    required this.running,
    required this.label,
    required this.onPressed,
  });

  final bool running;
  final String label;
  final VoidCallback? onPressed;

  static const size = 148.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final fill = enabled ? scheme.primary : scheme.surfaceContainerHighest;
    final ink = enabled ? scheme.onPrimary : scheme.onSurfaceVariant;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (running)
            SizedBox.square(
              dimension: size,
              child: CircularProgressIndicator(
                strokeWidth: 4,
                color: scheme.primary,
              ),
            ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: size - 16,
            height: size - 16,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: running ? scheme.primary.withValues(alpha: 0.12) : fill,
              boxShadow: enabled && !running
                  ? [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.45),
                        blurRadius: 24,
                      ),
                    ]
                  : null,
            ),
            child: Material(
              type: MaterialType.transparency,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onPressed,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.speed_rounded,
                          size: 36,
                          color: running ? scheme.primary : ink,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          label,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: running ? scheme.primary : ink,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One figure of the result: its name over the number and its unit.
class _Figure extends StatelessWidget {
  const _Figure({
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final String unit;

  /// The speeds stand out in the theme's green; the delays stay plain.
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accent ? scheme.primary : muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(color: muted),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Latin digits and the unit after the number, in any language.
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(
                    value,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: accent ? scheme.primary : scheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  unit,
                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
