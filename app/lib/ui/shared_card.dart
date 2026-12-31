import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../core/core_controller.dart';
import '../core/models.dart';
import '../l10n/app_localizations.dart';
import 'format.dart';
import 'widgets.dart';

/// The words for a refusal of the LOLO VPN panel (its `reason`,
/// core/internal/service/shared.go and panel/worker.js).
String sharedReasonText(AppLocalizations l, String reason) => switch (reason) {
  'not_linked' => l.sharedNotLinked,
  'relink_required' => l.sharedRelink,
  'code_required' => l.sharedCodeRequired,
  'code_invalid' => l.sharedCodeInvalid,
  'code_disabled' => l.sharedCodeDisabled,
  'code_expired' => l.sharedCodeExpired,
  'code_quota' => l.sharedCodeQuota,
  'code_in_use' || 'device' => l.sharedCodeInUse,
  'device_blocked' => l.sharedDeviceBlocked,
  'device_cap_daily' => l.sharedCapDaily,
  'device_cap_monthly' => l.sharedCapMonthly,
  'quota' => l.sharedQuota,
  'rate_limited' => l.sharedRateLimited,
  'panel_full' => l.sharedPanelFull,
  'unreachable' => l.sharedUnreachable,
  'unauthorized' => l.sharedWrongPassword,
  _ => l.sharedOther,
};

/// The connect failure a refusal of the panel leaves: `shared:<reason>`.
const sharedFailurePrefix = 'shared:';

/// The Accounts page's card for the shared account: whether this device
/// uses it or its own accounts, the access code, the data left, and the
/// owner's "share my account through the panel".
class SharedCard extends StatefulWidget {
  const SharedCard({super.key, required this.core, required this.shared});

  final CoreController core;
  final SharedInfo shared;

  @override
  State<SharedCard> createState() => _SharedCardState();
}

class _SharedCardState extends State<SharedCard> {
  final _code = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _ownerOpen = false;

  @override
  void dispose() {
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(CoreApi api) request) async {
    setState(() => _busy = true);
    try {
      await widget.core.call(request);
      await widget.core.refresh(accountsToo: true);
    } on CoreApiException catch (e) {
      if (mounted) {
        final l = AppLocalizations.of(context);
        showError(
          context,
          e.reason.isNotEmpty ? sharedReasonText(l, e.reason) : e.message,
        );
      }
    } on CoreUnavailable catch (e) {
      if (mounted) {
        showError(context, describeProblem(AppLocalizations.of(context), e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _setMode(String mode) => _run((api) => api.setSharedMode(mode));

  Future<void> _saveCode(String code) async {
    final l = AppLocalizations.of(context);
    var ok = false;
    await _run((api) async {
      await api.setSharedCode(code);
      ok = true;
    });
    if (!mounted || !ok) return;
    _code.clear();
    _toast(code.isEmpty ? l.sharedCodeRemove : l.sharedCodeSaved);
  }

  Future<void> _link() async {
    final l = AppLocalizations.of(context);
    var email = '';
    var ok = false;
    await _run((api) async {
      email = await api.linkShared(_password.text);
      ok = true;
    });
    if (!mounted || !ok) return;
    _password.clear();
    setState(() => _ownerOpen = false);
    _toast(l.sharedOwnerDone(email));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final shared = widget.shared;
    final last = shared.last;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final lines = <String>[
      if (last != null && last.quotaKnown)
        last.quotaUnlimited
            ? l.sharedDataUnlimited
            : l.sharedDataLeft(formatBytes(last.quotaRemaining)),
      if (last != null && last.dayBytes > 0)
        l.sharedDeviceToday(formatBytes(last.dayBytes)),
    ];
    return Panel(
      title: l.sharedTitle,
      icon: Icons.diversity_3_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<String>(
            segments: [
              ButtonSegment(
                value: SharedMode.auto,
                label: Text(l.sharedModeAuto),
                icon: const Icon(Icons.auto_mode_rounded),
              ),
              ButtonSegment(
                value: SharedMode.shared,
                label: Text(l.sharedModeShared),
                icon: const Icon(Icons.diversity_3_rounded),
              ),
              ButtonSegment(
                value: SharedMode.own,
                label: Text(l.sharedModeOwn),
                icon: const Icon(Icons.person_rounded),
              ),
            ],
            selected: {shared.mode},
            showSelectedIcon: false,
            onSelectionChanged: _busy ? null : (v) => _setMode(v.first),
          ),
          const SizedBox(height: 8),
          Text(l.sharedModeHint, style: theme.textTheme.bodySmall),
          if (shared.active) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  shared.stopped
                      ? Icons.error_outline_rounded
                      : Icons.check_circle_rounded,
                  color: shared.stopped
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    shared.stopped
                        ? sharedReasonText(l, shared.stopReason)
                        : l.sharedActive,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ],
          // Automatic fell back to this device's own sign-in: say why, so
          // the sign-in below is the way on rather than a dead end.
          if (!shared.active && shared.fallback.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: theme.colorScheme.onSurfaceVariant,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    sharedReasonText(l, shared.fallback),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
          ],
          for (final line in lines) ...[
            const SizedBox(height: 4),
            Text(line, style: muted),
          ],
          if (shared.mode != SharedMode.own) ...[
            const SizedBox(height: 16),
            if (shared.hasCode)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l.sharedCodeKept(shared.code),
                      textDirection: TextDirection.ltr,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => _saveCode(''),
                    child: Text(l.sharedCodeRemove),
                  ),
                ],
              )
            else
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _code,
                      enabled: !_busy,
                      textCapitalization: TextCapitalization.characters,
                      decoration: InputDecoration(
                        labelText: l.sharedCodeLabel,
                        helperText: l.sharedCodeHint,
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.key_rounded),
                      ),
                      onSubmitted: (v) =>
                          v.trim().isEmpty ? null : _saveCode(v.trim()),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.tonal(
                    onPressed: _busy
                        ? null
                        : () {
                            final v = _code.text.trim();
                            if (v.isNotEmpty) _saveCode(v);
                          },
                    child: Text(l.sharedCodeSave),
                  ),
                ],
              ),
          ],
          const SizedBox(height: 12),
          const Divider(height: 1),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              Icons.volunteer_activism_rounded,
              color: theme.colorScheme.primary,
            ),
            title: Text(l.sharedOwnerTitle),
            trailing: Icon(
              _ownerOpen
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
            ),
            onTap: () => setState(() => _ownerOpen = !_ownerOpen),
          ),
          if (_ownerOpen) ...[
            Text(l.sharedOwnerHint, style: muted),
            const SizedBox(height: 12),
            if (shared.ownAccounts == 0)
              Text(l.sharedOwnerNeedsAccount, style: theme.textTheme.bodyMedium)
            else
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _password,
                      enabled: !_busy,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: l.sharedAdminPassword,
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(
                          Icons.admin_panel_settings_rounded,
                        ),
                      ),
                      onSubmitted: (_) => _link(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _link,
                    child: Text(l.sharedOwnerButton),
                  ),
                ],
              ),
          ],
        ],
      ),
    );
  }
}
