import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lolo_vpn/core/models.dart';
import 'package:lolo_vpn/l10n/app_localizations.dart';
import 'package:lolo_vpn/ui/shared_card.dart';
import 'package:lolo_vpn/ui/widgets.dart';

const _reasons = [
  'not_linked',
  'relink_required',
  'code_required',
  'code_invalid',
  'code_disabled',
  'code_expired',
  'code_quota',
  'code_in_use',
  'device_blocked',
  'device_cap_daily',
  'device_cap_monthly',
  'quota',
  'rate_limited',
  'panel_full',
  'unreachable',
];

void main() {
  test('the shared account is parsed from the status', () {
    final status = CoreStatus.fromJson({
      'accounts': {'total': 0},
      'shared': {
        'available': true,
        'mode': 'auto',
        'active': true,
        'own_accounts': 0,
        'has_code': true,
        'code': 'ABCD••••',
        'last': {
          'ok': true,
          'mode': 'code',
          'linked': true,
          'quota': {
            'unlimited': false,
            'limit_bytes': 53687091200,
            'remaining_bytes': 10737418240,
            'reset_at': 1798761600000,
          },
          'device': {'day_bytes': 1024, 'cap_daily_bytes': 2048},
          'code_status': {'ok': true, 'name': 'friend', 'remaining_bytes': -1},
        },
      },
    });
    final shared = status.shared!;
    expect(shared.available, isTrue);
    expect(shared.active, isTrue);
    expect(shared.codeMode, isTrue);
    expect(shared.last!.quotaRemaining, 10737418240);
    expect(shared.last!.quotaResetAt, isNotNull);
    expect(shared.last!.dayBytes, 1024);
    expect(shared.last!.codeName, 'friend');
    // The shared account counts as one account while in use.
    expect(status.totalAccounts, 1);

    final own = CoreStatus.fromJson({
      'accounts': {'total': 2},
      'shared': {'available': true, 'mode': 'own', 'active': false},
    });
    expect(own.totalAccounts, 2);
    expect(
      CoreStatus.fromJson({
        'accounts': {'total': 0},
      }).totalAccounts,
      0,
    );
    expect(CoreStatus.fromJson({}).shared, isNull);
  });

  test('a panel without a linked account falls back to the sign-in', () {
    for (final reason in ['not_linked', 'relink_required', 'unreachable']) {
      final status = CoreStatus.fromJson({
        'accounts': {'total': 0},
        'state': {'phase': 'waiting', 'code': 'no_accounts'},
        'shared': {
          'available': true,
          'mode': 'auto',
          'active': false,
          'own_accounts': 0,
          'fallback': reason,
        },
      });
      expect(status.shared!.fallback, reason);
      // No account to connect with: the power button opens the sign-in
      // and the home page asks for an account, as before the panel.
      expect(status.totalAccounts, 0, reason: reason);
      final l = lookupAppLocalizations(const Locale('en'));
      expect(sharedReasonText(l, reason), isNot(l.sharedOther));
    }
    expect(
      CoreStatus.fromJson({
        'shared': {'available': true, 'active': true},
      }).shared!.fallback,
      isEmpty,
    );
  });

  test('every refusal of the panel has its words in every language', () {
    for (final locale in AppLocalizations.supportedLocales) {
      final l = lookupAppLocalizations(locale);
      final words = <String>{};
      for (final reason in _reasons) {
        final text = sharedReasonText(l, reason);
        expect(text, isNotEmpty, reason: '$locale $reason');
        expect(text, isNot(l.sharedOther), reason: '$locale $reason');
        words.add(text);
      }
      expect(words.length, _reasons.length, reason: '$locale');
      expect(sharedReasonText(l, 'something_new'), l.sharedOther);
    }
  });

  test('a refusal that stopped the connection is named', () {
    final l = lookupAppLocalizations(const Locale('fa'));
    expect(
      failureCodeText(l, '${sharedFailurePrefix}device_cap_daily'),
      l.sharedCapDaily,
    );
    expect(failureCodeText(l, '${sharedFailurePrefix}x'), l.sharedOther);
  });
}
