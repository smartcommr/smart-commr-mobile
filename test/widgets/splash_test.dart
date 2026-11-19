import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/core/l10n/hausa_fallback_delegates.dart';
import 'package:smart_commr/core/theme/app_colors.dart';
import 'package:smart_commr/core/theme/app_theme.dart';
import 'package:smart_commr/features/splash/splash_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

/// The launch screen (Phase 9 branding).
///
/// Its whole job is to be indistinguishable from the Android splash that precedes
/// it, so the things worth pinning are the ones that would break that illusion
/// silently: the background colour, the mark's size, and the fact that the mark
/// sits at the centre of the window rather than at the centre of a column that
/// also contains text.
Widget _harness({
  Locale locale = const Locale('en'),
  bool disableAnimations = false,
}) =>
    MaterialApp(
      locale: locale,
      theme: AppTheme.light(),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        HausaMaterialLocalizationsDelegate(),
        HausaCupertinoLocalizationsDelegate(),
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      // Inside the app, not around it: `MaterialApp` installs its own MediaQuery
      // from the view, so one wrapped outside is simply replaced and the flag
      // never reaches the widget under test.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: disableAnimations),
        child: child!,
      ),
      home: const SplashScreen(),
    );

/// The alpha of each of the three progress dots, left to right.
List<double> _dotAlphas(WidgetTester tester) => [
      for (var i = 0; i < 3; i++)
        ((tester
                    .widget<Container>(find.byKey(ValueKey('splash-dot-$i')))
                    .decoration! as BoxDecoration)
                .color!)
            .a,
    ];

/// Unmounts the screen so its ticker and its timer are disposed before the test
/// ends — otherwise the pending-timer check fails every test that ran one.
Future<void> _teardown(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

void main() {
  // Flutter builds no semantics tree until something asks for one.
  late SemanticsHandle semantics;
  setUp(() => semantics =
      TestWidgetsFlutterBinding.ensureInitialized().ensureSemantics());
  tearDown(() => semantics.dispose());

  testWidgets('the lockup is centred on the same navy the OS splash used',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_harness());
    await tester.pump();

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    // Shared byte-for-byte with brand_navy in the Android resources. If these two
    // ever drift the launch flashes between them, which is the one defect this
    // screen exists to prevent and the one nobody reports — it just looks like
    // the app is a bit cheap.
    expect(scaffold.backgroundColor, AppColors.brandNavy);

    final logo = tester.getCenter(find.byType(Image));
    final window = tester.getCenter(find.byType(Scaffold));
    expect(logo.dy, moreOrLessEquals(window.dy, epsilon: 0.5));
    expect(logo.dx, moreOrLessEquals(window.dx, epsilon: 0.5));

    // Constrained, not fixed: a 360 dp screen minus gutters has less than the
    // maximum to give, and clipping the signature is worse than shrinking it.
    expect(tester.getSize(find.byType(Image)).width,
        lessThanOrEqualTo(SplashScreen.lockupMaxWidth));

    await _teardown(tester);
  });

  testWidgets('it says nothing for the first moments, then explains itself',
      (tester) async {
    await tester.pumpWidget(_harness());
    await tester.pump();

    // A release cold start is ~2.2 s (M-NFR-002), so on a healthy launch this
    // line never appears at all — showing it immediately would put a "please
    // wait" on a screen nobody waited on.
    expect(find.text('Getting things ready…'), findsNothing);

    await tester
        .pump(SplashScreen.speakUpAfter + const Duration(milliseconds: 50));
    expect(find.text('Getting things ready…'), findsOneWidget);

    await _teardown(tester);
  });

  testWidgets('the artwork carries a localized description for anyone who cannot see it',
      (tester) async {
    await tester.pumpWidget(_harness(locale: const Locale('ha')));
    await tester.pump();

    // The lockup's own tagline is English pixels, and a logo is not translated —
    // but the audience that cannot see it should still be told what the app is,
    // in their own language. So the words are the screen-reader description
    // rather than a second, unreadable line of type under the artwork.
    //
    // Matched the way an assistive technology would, rather than by reaching for
    // a particular `Semantics` widget: Material builds a dozen of its own and
    // `find.byType(Semantics).first` tests whichever one happens to be outermost.
    expect(
      find.bySemanticsLabel(
          RegExp(r'SMART CoMM-R\. Tattarawa · Sa ido · Bayar da rahoto')),
      findsOneWidget,
    );

    await _teardown(tester);
  });

  testWidgets('reduced motion stops the dots without emptying the screen',
      (tester) async {
    await tester.pumpWidget(_harness(disableAnimations: true));
    await tester.pump();

    // Three dots, still there, just still. An accessibility setting that removed
    // the indicator entirely would leave a screen that merely looks frozen.
    //
    // Asserted on the dots' own colour rather than on the absence of an
    // `AnimatedBuilder`: Material builds several of its own, so that finder was
    // testing the framework rather than this screen.
    expect(_dotAlphas(tester), hasLength(3));
    expect(_dotAlphas(tester).toSet(), hasLength(1),
        reason: 'with animations off every dot should be lit the same');

    await _teardown(tester);
  });

  testWidgets('with motion on, the dots are lit unevenly — it is a wave',
      (tester) async {
    await tester.pumpWidget(_harness());
    // A third of the way into the 1400 ms cycle, the three dots are at three
    // different points of the wave. If they were ever all equal the row would read
    // as one blinking block rather than as three things advancing.
    await tester.pump(const Duration(milliseconds: 300));

    expect(_dotAlphas(tester).toSet().length, greaterThan(1));

    await _teardown(tester);
  });

  testWidgets('nothing overflows at the narrow floor, in either language',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    for (final locale in [const Locale('en'), const Locale('ha')]) {
      await tester.pumpWidget(_harness(locale: locale));
      await tester.pump(const Duration(seconds: 3));
      expect(tester.takeException(), isNull,
          reason: '$locale overflows on a 360 dp screen');
      await _teardown(tester);
    }
  });
}
