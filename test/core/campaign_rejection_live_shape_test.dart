import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/services/campaign_crosschecks.dart';

/// The rejection shape as the **live server actually sends it** (10.8, §7.4).
///
/// `test/golden/campaign_rejection/rejected_tally.json` was captured by pushing a
/// deliberately-violating REP-07 tally at a running instance — recorded rather
/// than written, because every other test in this repo asserts against a shape
/// *I chose*, and a parser agreeing with its author's assumption is the failure
/// mode that took MON-04 four attempts in Phase 9.
///
/// It cannot be re-derived from the app any more: the device gate refuses this
/// record before it leaves, which is the whole point of Phase 10. So the captured
/// response is the only evidence, and it is kept.
void main() {
  final file =
      File('test/golden/campaign_rejection/rejected_tally.json');

  late Map<String, Object?> result;

  setUpAll(() {
    expect(file.existsSync(), isTrue,
        reason: 'the captured live rejection is missing — re-capture it before '
            'trusting anything below (see the file\'s own header)');
    result = ((jsonDecode(file.readAsStringSync()) as Map)['result'] as Map)
        .cast<String, Object?>();
  });

  test('the fields PushService switches on are the ones the server sends', () {
    // `_statusRejected`, `reason` and `errors` — the three the reject branch
    // reads. A server that renamed any of them would leave the device treating a
    // refusal as a transport failure and retrying it for ever.
    expect(result['status'], 'rejected');
    expect(result['reason'], isA<String>());
    expect(result['errors'], isA<List<Object?>>());
    expect(result['server_id'], isNull);
  });

  test('every error carries the code, path and message the device relies on', () {
    for (final entry in result['errors']! as List<Object?>) {
      final e = (entry as Map).cast<String, Object?>();
      expect(e['code'], isA<String>());
      expect(e['path'], isA<String>());
      expect(e['message'], isA<String>());
      // Non-empty, because `_serverErrorsOf` drops an entry missing either — an
      // error it cannot place is one the worker never sees on a field.
      expect((e['path']! as String), isNotEmpty);
      expect((e['message']! as String), isNotEmpty);
    }
  });

  test('the codes are ours, so a rejection like this reads as a divergence', () {
    final codes = {
      for (final e in result['errors']! as List<Object?>) (e as Map)['code'] as String,
    };
    expect(codes.intersection(kCampaignCrossCheckCodes), isNotEmpty,
        reason: 'these are the shared rules, so the device catching none of them '
            'is exactly what _reportCrossCheckDivergence exists to shout about');
  });

  test('the paths index the submitted array, which is how they are matched', () {
    // `households/0/children_immunized`, not `households/23/...`: the server
    // addresses the position in the array it received, while the *message* names
    // the household by its recorded `n`. `serverIssuesIn` builds the same
    // positional path as it walks, so the two meet — and a version of it that had
    // used the label would have missed by 23.
    final paths = [
      for (final e in result['errors']! as List<Object?>) (e as Map)['path'] as String,
    ];
    expect(paths, contains('households/0/children_immunized'));
    expect(paths, contains('vaccine_accountability/0/vials_used'));
  });

  test('the messages are byte-identical to the ones this device produces', () {
    // The strongest assertion available, and the reason the corpus exists: the
    // sentence a worker reads at capture and the sentence a reviewer reads on a
    // refusal are the same string, produced twice.
    final ours = checkTally(const {
      'households': [
        {'n': 23, 'children_u5': 4, 'children_immunized': 5}
      ],
      'vaccine_accountability': [
        {
          'vaccine': 'nopv2',
          'vials_received': 6,
          'vials_used': 9,
          'vials_returned': 3,
        }
      ],
    });
    final theirs = [
      for (final e in result['errors']! as List<Object?>) (e as Map)['message'] as String,
    ];

    for (final message in theirs) {
      expect(ours.map((v) => v.message), contains(message),
          reason: 'the server said "$message" and this device would not say it '
              'the same way — one of the two implementations has drifted');
    }
    // And the same the other way, on the same payload: neither side may hold a
    // rule the other does not.
    expect(ours.map((v) => v.message).toSet(), theirs.toSet());
  });

  test('the reason line is the messages joined, not a separate wording', () {
    // My Work shows `reason` when there is no field-level detail, so it must not
    // introduce a third phrasing of the same fault.
    final reason = result['reason']! as String;
    for (final entry in result['errors']! as List<Object?>) {
      expect(reason, contains((entry as Map)['message'] as String));
    }
  });
}
