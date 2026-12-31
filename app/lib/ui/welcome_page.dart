import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../app_settings.dart';
import '../core/android_core.dart';
import '../core/core_controller.dart';
import '../core/models.dart';
import '../l10n/app_localizations.dart';
import 'widgets.dart';

/// The first run: the user picks a language and a country, and the
/// country's sites go directly (the core's routing region).
class WelcomePage extends StatefulWidget {
  const WelcomePage({super.key, required this.core, required this.settings});

  final CoreController core;
  final AppSettings settings;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  late String _language;
  late String _region;

  /// A manual region choice always wins over desktop language suggestions.
  bool _regionPicked = false;
  bool _saving = false;

  /// Connect through LOLO's shared account (the default) rather than an
  /// account of the user's own.
  bool _useShared = true;

  @override
  void initState() {
    super.initState();
    final system = PlatformDispatcher.instance.locale;
    _language = widget.settings.language.isNotEmpty
        ? widget.settings.language
        : AppSettings.languageFor(system);
    _region =
        widget.settings.firstRunRegion ??
        AppSettings.suggestedRegion(_language, system.countryCode);
  }

  void _pickLanguage(String language) {
    setState(() {
      _language = language;
      if (widget.settings.firstRunRegion == null && !_regionPicked) {
        _region = AppSettings.regionForLanguage(language) ?? _region;
      }
    });
    // Show the page in the chosen language at once.
    widget.settings.update(language: language);
  }

  Future<void> _start() async {
    setState(() => _saving = true);
    final region = _region;
    await runShowingErrors(
      context,
      () => widget.core.editSettings((config) {
        final routing = config['routing'];
        if (routing is! Map<String, Object?>) return;
        routing['enabled'] = region.isNotEmpty;
        if (region.isNotEmpty) routing['region'] = region;
      }),
    );
    final shared = widget.core.status?.shared;
    if (shared != null && shared.available) {
      final mode = _useShared ? SharedMode.auto : SharedMode.own;
      if (shared.mode != mode && mounted) {
        await runShowingErrors(
          context,
          () => widget.core.call((api) => api.setSharedMode(mode)),
        );
      }
    }
    widget.settings.update(language: _language, firstRun: false);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Panel(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.shield_rounded,
                    size: 56,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    l.welcomeTitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l.welcomeBody,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 28),
                  DropdownButtonFormField<String>(
                    initialValue: _language,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: l.language,
                      prefixIcon: const Icon(Icons.translate_rounded),
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) => _pickLanguage(v!),
                    items: [
                      for (final code in AppSettings.supportedLanguages)
                        DropdownMenuItem(
                          value: code,
                          child: LanguageLabel(code),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    key: ValueKey(_region),
                    initialValue: _region,
                    decoration: InputDecoration(
                      labelText: l.region,
                      helperText: l.routingDirectHint,
                      helperMaxLines: 3,
                      prefixIcon: const Icon(Icons.alt_route_rounded),
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() {
                      _region = v!;
                      _regionPicked = true;
                    }),
                    items: [
                      for (final r in AppSettings.regions)
                        DropdownMenuItem(
                          value: r,
                          child: Text(regionName(l, r)),
                        ),
                    ],
                  ),
                  if (widget.core.status?.shared?.available ?? false) ...[
                    const SizedBox(height: 20),
                    Text(
                      l.welcomeConnectHow,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    _ConnectChoice(
                      selected: _useShared,
                      icon: Icons.diversity_3_rounded,
                      title: l.welcomeShared,
                      subtitle: l.welcomeSharedHint,
                      onTap: () => setState(() => _useShared = true),
                    ),
                    const SizedBox(height: 8),
                    _ConnectChoice(
                      selected: !_useShared,
                      icon: Icons.person_rounded,
                      title: l.welcomeOwn,
                      subtitle: l.welcomeOwnHint,
                      onTap: () => setState(() => _useShared = false),
                    ),
                  ],
                  const SizedBox(height: 28),
                  FilledButton(
                    // A TV starts on Start: the remote's OK goes on with
                    // the language and the country it found.
                    autofocus: Platform.isAndroid && AndroidCore.isTv,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    onPressed: _saving ? null : _start,
                    child: Text(l.start),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One way to connect on the first run, chosen with a tap.
class _ConnectChoice extends StatelessWidget {
  const _ConnectChoice({
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: selected ? scheme.primaryContainer : scheme.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? scheme.primary : scheme.outlineVariant,
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(icon, color: selected ? scheme.primary : null),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: selected ? scheme.primary : scheme.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
