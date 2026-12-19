import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/core_api.dart';
import '../core/core_controller.dart';
import 'format.dart';
import 'widgets.dart';

/// The access code from the LOLO VPN panel: without one (or with one that
/// ran out) a card asks for it; with one, a line shows the data left and
/// the days left. Nothing when the core needs no code.
class LicenseCard extends StatefulWidget {
  const LicenseCard({super.key, required this.core});

  final CoreController core;

  @override
  State<LicenseCard> createState() => _LicenseCardState();
}

class _LicenseCardState extends State<LicenseCard> {
  Map<String, Object?>? _license;
  final _code = TextEditingController();
  bool _busy = false;
  bool _editing = false;
  String _error = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final j = await widget.core.call((api) => api.license());
      if (mounted) setState(() => _license = j);
    } on CoreApiException {
      // A core without codes.
    } on CoreUnavailable {
      // The shell shows it.
    }
  }

  Future<void> _activate() async {
    final code = _code.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final j = await widget.core.call((api) => api.setLicense(code));
      if (!mounted) return;
      setState(() {
        _license = j;
        _editing = false;
        _code.clear();
      });
    } on CoreApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on CoreUnavailable catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final j = _license;
    if (j == null || j['required'] != true) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final fa = Localizations.localeOf(context).languageCode == 'fa';
    final status = j['status'] is Map<String, Object?>
        ? j['status']! as Map<String, Object?>
        : const <String, Object?>{};
    final ok = j['has_code'] == true && status['ok'] == true;
    if (ok && !_editing) {
      final quota = (status['quota_bytes'] as num?)?.toInt() ?? 0;
      final used = (status['used_bytes'] as num?)?.toInt() ?? 0;
      final expires = (status['expires_at'] as num?)?.toInt() ?? 0;
      final left = quota > 0
          ? formatBytes(math.max(0, quota - used))
          : (fa ? 'نامحدود' : 'Unlimited');
      final days = expires > 0
          ? DateTime.fromMillisecondsSinceEpoch(
              expires,
            ).difference(DateTime.now()).inDays
          : null;
      final text = fa
          ? 'حجم باقی‌مانده: $left${days == null ? '' : '  ·  $days روز'}'
          : 'Data left: $left${days == null ? '' : '  ·  $days days'}';
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              Icons.verified_rounded,
              size: 18,
              color: StatusColors.good,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (quota > 0) ...[
              const SizedBox(width: 10),
              SizedBox(
                width: 70,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: quota == 0 ? 0 : (used / quota).clamp(0.0, 1.0),
                    minHeight: 5,
                    color: StatusColors.good,
                  ),
                ),
              ),
            ],
            IconButton(
              tooltip: fa ? 'تغییر کد' : 'Change code',
              icon: const Icon(Icons.edit_outlined, size: 18),
              onPressed: () => setState(() => _editing = true),
            ),
          ],
        ),
      );
    }
    final message = j['has_code'] == true && status['message'] is String
        ? status['message']! as String
        : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: StatusColors.good.withValues(alpha: 0.45)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.vpn_key_rounded, color: StatusColors.good),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      fa ? 'کد دسترسی LOLO VPN' : 'LOLO VPN access code',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                message.isNotEmpty
                    ? message
                    : fa
                    ? 'برای وصل شدن، کدی که از مدیر گرفتی رو وارد کن.'
                    : 'Enter the code you got from the admin to connect.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: message.isNotEmpty
                      ? StatusColors.bad
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _code,
                      textDirection: TextDirection.ltr,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'LOLO-XXXX-XXXX-XXXX',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _activate(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _activate,
                    child: _busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(fa ? 'فعال‌سازی' : 'Activate'),
                  ),
                  if (_editing) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() => _editing = false),
                    ),
                  ],
                ],
              ),
              if (_error.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: StatusColors.bad,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
