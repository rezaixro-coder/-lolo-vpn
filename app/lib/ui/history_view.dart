import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/core_api.dart';
import '../core/core_controller.dart';
import 'format.dart';
import 'widgets.dart';

/// The site history: every site this device reached through LOLO VPN, kept
/// by the core on this device only (`history/<day>.jsonl` in its data
/// folder, for 30 days). One row per site with its visits, data, and when
/// it was last reached; a period, a filter, copy as CSV, clear, and a
/// switch that turns the history off.
class HistoryView extends StatefulWidget {
  const HistoryView({super.key, required this.core});

  final CoreController core;

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _Site {
  _Site.fromJson(Map<String, Object?> j)
    : host = j['host'] as String? ?? '',
      visits = (j['visits'] as num?)?.toInt() ?? 0,
      up = (j['up'] as num?)?.toInt() ?? 0,
      down = (j['down'] as num?)?.toInt() ?? 0,
      last = DateTime.fromMillisecondsSinceEpoch(
        (j['last'] as num?)?.toInt() ?? 0,
      ),
      route = j['route'] as String? ?? '';

  final String host;
  final int visits;
  final int up;
  final int down;
  final DateTime last;
  final String route;
}

/// The page's words: Persian when the app is in Persian, else English.
class _Words {
  const _Words(this.fa);

  final bool fa;

  String get today => fa ? 'امروز' : 'Today';
  String get week => fa ? '۷ روز' : '7 days';
  String get month => fa ? '۳۰ روز' : '30 days';
  String get filter => fa ? 'جستجوی سایت' : 'Search sites';
  String get on => fa ? 'ثبت تاریخچه' : 'Keep history';
  String get copy => fa ? 'کپی به صورت CSV' : 'Copy as CSV';
  String get copied => fa ? 'تاریخچه کپی شد' : 'History copied';
  String get clear => fa ? 'پاک کردن تاریخچه' : 'Clear history';
  String get clearAsk => fa
      ? 'همه‌ی تاریخچه‌ی سایت‌ها از این دستگاه پاک شود؟'
      : 'Delete the whole site history from this device?';
  String get cancel => fa ? 'انصراف' : 'Cancel';
  String get delete => fa ? 'پاک کن' : 'Delete';
  String get empty => fa
      ? 'هنوز سایتی ثبت نشده. وقتی وصل باشی، هر سایتی که باز کنی این‌جا می‌آید.'
      : 'No sites yet. While connected, every site you open shows up here.';
  String get off => fa
      ? 'ثبت تاریخچه خاموش است.'
      : 'The site history is off.';
  String get note => fa
      ? 'فقط روی همین دستگاه نگه داشته می‌شود و ۳۰ روز می‌ماند.'
      : 'Kept on this device only, for 30 days.';
  String sites(int n) => fa ? '$n سایت' : '$n sites';
  String visits(int n) => fa ? '$n بار' : '$n visits';
  String get total => fa ? 'کل داده' : 'Total data';
  String route(String r) => switch (r) {
    'vpn' => 'VPN',
    'warp' => 'WARP',
    'direct' => fa ? 'مستقیم' : 'Direct',
    'blocked' => fa ? 'مسدود' : 'Blocked',
    'failed' => fa ? 'ناموفق' : 'Failed',
    'port' => fa ? 'پورت بسته' : 'Port refused',
    _ => r,
  };
}

class _HistoryViewState extends State<HistoryView> {
  int _days = 1;
  String _query = '';
  bool _enabled = true;
  int _connections = 0;
  List<_Site> _sites = const [];
  bool _loaded = false;
  bool _reading = false;
  Timer? _timer;
  Timer? _typing;

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _typing?.cancel();
    super.dispose();
  }

  void _take(Map<String, Object?> j) {
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _enabled = j['enabled'] as bool? ?? true;
      _connections = (j['connections'] as num?)?.toInt() ?? 0;
      _sites = [
        for (final s in (j['sites'] as List<Object?>? ?? const []))
          if (s is Map<String, Object?>) _Site.fromJson(s),
      ];
    });
  }

  Future<void> _read([
    Future<Map<String, Object?>> Function(CoreApi api)? request,
  ]) async {
    if (_reading && request == null) return;
    _reading = true;
    try {
      _take(
        await widget.core.call(
          request ?? (api) => api.history(days: _days, query: _query),
        ),
      );
    } on CoreApiException {
      // The next tick tries again.
    } on CoreUnavailable {
      // The shell shows it.
    } finally {
      _reading = false;
    }
  }

  Future<void> _copy(_Words w) async {
    try {
      final csv = await widget.core.call((api) => api.historyCsv(_days));
      await Clipboard.setData(ClipboardData(text: csv));
      if (mounted) showError(context, w.copied);
    } on CoreApiException {
      // Nothing to copy.
    } on CoreUnavailable {
      // The shell shows it.
    }
  }

  Future<void> _clear(_Words w) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(w.clear),
        content: Text(w.clearAsk),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(w.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(w.delete),
          ),
        ],
      ),
    );
    if (yes == true) await _read((api) => api.clearHistory());
  }

  Color _routeColor(String r, ThemeData theme) => switch (r) {
    'vpn' || 'warp' => StatusColors.good,
    'direct' => theme.colorScheme.onSurfaceVariant,
    'blocked' || 'failed' || 'port' => StatusColors.bad,
    _ => theme.colorScheme.onSurfaceVariant,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final w = _Words(Localizations.localeOf(context).languageCode == 'fa');
    final totalData = _sites.fold<int>(0, (n, s) => n + s.up + s.down);
    final tools = Wrap(
      spacing: 12,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: 1, label: Text(w.today)),
            ButtonSegment(value: 7, label: Text(w.week)),
            ButtonSegment(value: 30, label: Text(w.month)),
          ],
          selected: {_days},
          onSelectionChanged: (v) {
            setState(() => _days = v.first);
            _read();
          },
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260),
          child: TextField(
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              hintText: w.filter,
              border: const OutlineInputBorder(),
            ),
            onChanged: (v) {
              _query = v.trim();
              _typing?.cancel();
              _typing = Timer(const Duration(milliseconds: 300), _read);
            },
          ),
        ),
        LabeledSwitch(
          label: w.on,
          value: _enabled,
          onChanged: (v) => _read((api) => api.setHistoryEnabled(v)),
        ),
        IconButton(
          tooltip: w.copy,
          icon: const Icon(Icons.copy_rounded),
          onPressed: _sites.isEmpty ? null : () => _copy(w),
        ),
        IconButton(
          tooltip: w.clear,
          icon: const Icon(Icons.delete_sweep_outlined),
          onPressed: _sites.isEmpty ? null : () => _clear(w),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tools,
        const SizedBox(height: 12),
        Text(
          _sites.isEmpty
              ? w.note
              : '${w.sites(_sites.length)}  ·  ${w.visits(_connections)}  ·  '
                    '${w.total}: ${formatBytes(totalData)}  ·  ${w.note}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            child: !_loaded
                ? const SizedBox.shrink()
                : _sites.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _enabled ? w.empty : w.off,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: _sites.length,
                    separatorBuilder: (context, index) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final s = _sites[i];
                      final color = _routeColor(s.route, theme);
                      return ListTile(
                        dense: true,
                        leading: CircleAvatar(
                          radius: 16,
                          backgroundColor: color.withValues(alpha: 0.14),
                          child: Text(
                            s.host.isEmpty ? '?' : s.host[0].toUpperCase(),
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        title: Text(
                          s.host,
                          textDirection: TextDirection.ltr,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '${w.visits(s.visits)}  ·  '
                          '${formatBytes(s.up + s.down)}  ·  ${w.route(s.route)}',
                        ),
                        trailing: Text(
                          _days == 1
                              ? formatTime(s.last)
                              : '${s.last.month}/${s.last.day} ${formatTime(s.last)}',
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
