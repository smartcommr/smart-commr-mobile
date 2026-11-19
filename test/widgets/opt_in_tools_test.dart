import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_commr/app/app.dart';
import 'package:smart_commr/app/di.dart';
import 'package:smart_commr/core/constants/tools.dart';

import '../helpers/boot.dart';

/// The opt-in gate: the weekly and monthly reports (REP-01/02) are off the
/// capture grid until Settings puts them there.
///
/// The second gate in this app that *hides* a tool rather than explaining it,
/// and the reason it is allowed to is that the worker owns it. A DIP gate is
/// decided by the server and a `supervisorOnly` badge by the role, so both need
/// something on screen to account for themselves; this one is accounted for by
/// the switch that set it, which names both tools and sits where a worker
/// looking for a missing tool would look.
///
/// Why hide them at all: a weekly and a monthly report come due on a handful of
/// days a month, so for most workers on most days they were two of five
/// Reporting tiles that could not be filed — and a grid that is mostly
/// not-for-today teaches people to stop reading it. REP-05 is not gated: an
/// activity report is filed when an activity happens, which is any day.
Future<void> _openSettings(WidgetTester tester) async {
  getIt<GoRouter>().go('/settings');
  await tester.pumpAndSettle();
}

Future<void> _tallCapture(WidgetTester tester) async {
  // Same reasoning as `rep_context_gate_test`: a sliver grid does not build
  // what is off-screen, and Reporting is the last section.
  tester.view.physicalSize = const Size(600, 6000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('the rule itself, without a widget', () {
    test('the periodic reports are hidden until the switch is on', () {
      final off = visibleToolsIn(ToolCategory.reporting,
          hasDipDay: true, showOptIn: false);
      final on = visibleToolsIn(ToolCategory.reporting,
          hasDipDay: true, showOptIn: true);

      expect(off.map((t) => t.code), isNot(contains('REP-01')));
      expect(off.map((t) => t.code), isNot(contains('REP-02')));
      expect(off.map((t) => t.code), contains('REP-05'),
          reason: 'an activity report is filable on any day, so it is not gated');
      expect(on.map((t) => t.code), containsAll(['REP-01', 'REP-02', 'REP-05']));
    });

    test('the two gates are independent', () {
      // The failure this rules out: wiring `optIn` through the same condition as
      // `dipGated` would make the periodic reports appear the moment a campaign
      // day arrived, which is neither what the switch says nor what a worker
      // asked for.
      final campaignNoOptIn = visibleToolsIn(ToolCategory.reporting,
          hasDipDay: true, showOptIn: false);
      expect(campaignNoOptIn.map((t) => t.code),
          containsAll(['REP-05', 'REP-06', 'REP-07']));
      expect(campaignNoOptIn.map((t) => t.code), isNot(contains('REP-01')));

      final optInNoCampaign = visibleToolsIn(ToolCategory.reporting,
          hasDipDay: false, showOptIn: true);
      expect(optInNoCampaign.map((t) => t.code),
          containsAll(['REP-01', 'REP-02', 'REP-05']));
      expect(optInNoCampaign.map((t) => t.code), isNot(contains('REP-07')));
    });

    test('nothing outside Reporting is affected', () {
      // Cheap, and invisible if it breaks: marking another tool `optIn` by
      // accident would remove it from every handset that has never opened
      // Settings, with no error and no tile to wonder about.
      for (final category in ToolCategory.values) {
        if (category == ToolCategory.reporting) continue;
        expect(
          visibleToolsIn(category, hasDipDay: true, showOptIn: false),
          equals(toolsIn(category)),
          reason: '$category must not depend on the Settings switch',
        );
      }
    });
  });

  group('on the device', () {
    setUp(() => GetIt.instance.reset());

    testWidgets('a fresh handset does not show them', (tester) async {
      await _tallCapture(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();
      await landOnCapture(tester);

      expect(find.text('Weekly Report'), findsNothing);
      expect(find.text('Monthly Report'), findsNothing);
      expect(find.text('Activity Report'), findsOneWidget,
          reason: 'the Reporting section is still populated');
    });

    testWidgets('the switch puts them on the grid, with no restart',
        (tester) async {
      // The whole point of reading the preference from a cubit rather than in
      // `_loadGrid`: the switch is in another tab, so there is no pop back to
      // the grid to hang a refresh on. A worker who turns it on and taps
      // Capture must find the tiles already there.
      await _tallCapture(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();

      await _openSettings(tester);
      expect(find.text('Weekly and monthly reports'), findsOneWidget,
          reason: 'the switch names the tools it governs — it is their only '
              'explanation for being absent');
      await tester.tap(find.byKey(const ValueKey('settings-periodic-reports')));
      await tester.pumpAndSettle();

      await landOnCapture(tester);
      expect(find.text('Weekly Report'), findsOneWidget);
      expect(find.text('Monthly Report'), findsOneWidget);
    });

    testWidgets('turning it back off removes them again', (tester) async {
      await _tallCapture(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();

      final switchKey = find.byKey(const ValueKey('settings-periodic-reports'));
      await _openSettings(tester);
      await tester.tap(switchKey);
      await tester.pumpAndSettle();
      await landOnCapture(tester);
      expect(find.text('Weekly Report'), findsOneWidget);

      await _openSettings(tester);
      await tester.tap(switchKey);
      await tester.pumpAndSettle();
      await landOnCapture(tester);
      expect(find.text('Weekly Report'), findsNothing);
    });

    testWidgets('the choice survives a restart', (tester) async {
      // Written to prefs, not held in memory: a worker who turns the reports on
      // should not have to do it again after the app is killed, which on these
      // handsets happens whenever something else needs the RAM.
      await _tallCapture(tester);
      await configureReadyDevice();
      await tester.pumpWidget(const SmartCommrApp());
      await tester.pumpAndSettle();

      await _openSettings(tester);
      await tester.tap(find.byKey(const ValueKey('settings-periodic-reports')));
      await tester.pumpAndSettle();

      expect(
        (await SharedPreferences.getInstance()).getBool('show_opt_in_tools'),
        isTrue,
        reason: 'the switch is stored, not merely emitted',
      );
    });
  });
}
