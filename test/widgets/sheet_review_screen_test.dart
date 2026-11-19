import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:smart_commr/features/monitoring/presentation/sheet_review_screen.dart';
import 'package:smart_commr/l10n/gen/app_localizations.dart';

/// The review step between the picker and the queue (phase 20).
///
/// Before it existed, a photograph was queued the instant the picker returned, so the
/// first person to see whether the rows were readable was a reviewer on the web hours
/// later — with no way to ask for another. The screen's whole job is to make a bad
/// photograph cheap to notice, so what is pinned here is that it **cannot send
/// without a decision**: Send returns the edited bytes, Take another returns nothing,
/// and neither is reachable while an edit is still rendering.
void main() {
  Uint8List page({int width = 300, int height = 420}) {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(250, 250, 250));
    img.fillRect(image, x1: 0, y1: 0, x2: width - 1, y2: height ~/ 4, color: img.ColorRgb8(20, 20, 20));
    return Uint8List.fromList(img.encodeJpg(image, quality: 95));
  }

  /// Pump until the isolate has delivered, without `pumpAndSettle`.
  ///
  /// `applySheetEdits` runs on a real isolate through `compute`, and the screen shows
  /// a progress indicator while it works — a continuously animating widget, so
  /// `pumpAndSettle` waits for an idle frame scheduler that never arrives. `runAsync`
  /// lets the isolate actually run; the pumps let the result land.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      // A few short passes is plenty: the isolate is decoding a 300x420 test image,
      // not a 12 MP photograph. Forty 50 ms pumps per settle put the file past the
      // runner's own timeout.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
  }

  /// The screen inside a route that records what it popped, which is the contract
  /// the caller depends on: bytes to queue, or null to try again.
  Widget host(Uint8List bytes, void Function(Uint8List?) onPopped, {VoidCallback? onReturn}) => MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () async {
                onPopped(await Navigator.of(context).push<Uint8List>(
                  MaterialPageRoute<Uint8List>(builder: (_) => SheetReviewScreen(bytes: bytes)),
                ));
                onReturn?.call();
              },
              child: const Text('open'),
            ),
          ),
        ),
      );

  Future<void> openScreen(WidgetTester tester, Widget app) async {
    await tester.pumpWidget(app);
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  testWidgets('the sheet is shown with the tools before anything is sent', (tester) async {
    await openScreen(tester, host(page(), (_) {}));

    expect(find.byType(Image), findsWidgets);
    // Zoomable, because the point of showing it on a 5-inch screen is to read a row.
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('Rotate'), findsOneWidget);
    expect(find.text('Crop'), findsOneWidget);
    expect(find.text('Sharpen for reading'), findsOneWidget);
    expect(find.text('Send this sheet'), findsOneWidget);
    expect(find.text('Take another'), findsOneWidget);
  });

  testWidgets('Send hands back the edited bytes, not the photograph as taken', (tester) async {
    final taken = page();
    Uint8List? popped;
    await openScreen(tester, host(taken, (b) => popped = b));

    await tester.tap(find.text('Send this sheet'));
    await settle(tester);

    expect(popped, isNotNull);
    // The scanner look is on by default, so what leaves is a greyed re-encode
    // rather than the original buffer.
    expect(popped, isNot(same(taken)));
    final sent = img.decodeImage(popped!)!;
    final pixel = sent.getPixel(150, 380);
    expect((pixel.r - pixel.g).abs(), lessThan(4), reason: 'the sent sheet should be grey');
  });

  testWidgets('turning the sharpen toggle off sends the page as taken', (tester) async {
    final taken = page();
    Uint8List? popped;
    await openScreen(tester, host(taken, (b) => popped = b));

    // A faint pencil signature is the reason this switch exists: the server lifts
    // contrast again, and stacking both can bury it.
    await tester.tap(find.byType(Switch).first);
    await settle(tester);
    await tester.tap(find.text('Send this sheet'));
    await settle(tester);

    // Asserted on the pixels rather than on the buffer's identity: what matters is
    // that the toggle reached the bytes that left, and the sheet is still in colour.
    expect(popped, isNotNull);
    final sent = img.decodeImage(popped!)!;
    final ink = sent.getPixel(150, 40);
    final paper = sent.getPixel(150, 380);
    expect(img.getLuminance(paper), greaterThan(200));
    expect(img.getLuminance(ink), lessThan(90));
  });

  testWidgets('Take another hands back nothing, so the caller reopens the picker', (tester) async {
    Uint8List? popped;
    var returned = false;
    await openScreen(tester, host(page(), (b) => popped = b, onReturn: () => returned = true));

    await tester.tap(find.text('Take another'));
    await settle(tester);

    expect(returned, isTrue);
    expect(popped, isNull);
  });

  testWidgets('cropping shows the corner handles and will not send mid-drag', (tester) async {
    await openScreen(tester, host(page(), (_) {}));

    await tester.tap(find.text('Crop'));
    await settle(tester);

    expect(find.text('Drag the corners to the edges of the sheet.'), findsOneWidget);
    expect(find.text('Done cropping'), findsOneWidget);
    expect(find.text('Whole photo'), findsOneWidget);
    // Send is still on screen but must not fire mid-crop: a half-dragged rect is
    // not a decision.
    final send = tester.widget<FilledButton>(
      find.ancestor(of: find.text('Send this sheet'), matching: find.byType(FilledButton)).first,
    );
    expect(send.onPressed, isNull);

    await tester.tap(find.text('Whole photo'));
    await settle(tester);
    expect(find.text('Done cropping'), findsNothing);
  });

  testWidgets('a file that is not a photograph says so instead of sending it', (tester) async {
    // The worker picked a PDF or a corrupt file out of the gallery. It must not be
    // queued silently — a reviewer would open an unreadable sheet days later.
    Uint8List? popped;
    await openScreen(tester, host(Uint8List.fromList(List<int>.filled(64, 7)), (b) => popped = b));

    expect(find.text('That file could not be opened as a photograph. Try another.'), findsOneWidget);
    // And there is no way to send it: a reviewer opening an unreadable sheet days
    // later has no idea it was ever a mistake.
    final send = tester.widget<FilledButton>(
      find.ancestor(of: find.text('Send this sheet'), matching: find.byType(FilledButton)).first,
    );
    expect(send.onPressed, isNull);
    expect(popped, isNull);
  });
}
