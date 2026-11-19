import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:smart_commr/core/media/sheet_edits.dart';

/// Rotate, crop and the scanner look, applied to a sheet before it is queued
/// (phase 20).
///
/// These run on the bytes that leave the handset, so the failures worth pinning are
/// the ones that would send the wrong pixels: a crop that keeps the wrong region, a
/// rotation that silently drags a stale crop with it, and an unreadable file that
/// takes the whole capture down with it rather than being sent as-is.
void main() {
  /// A page with a distinctive dark band across its top quarter, so a rotation or a
  /// crop can be *located* in the output rather than merely measured.
  Uint8List page({int width = 400, int height = 600}) {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8(250, 250, 250));
    img.fillRect(image, x1: 0, y1: 0, x2: width - 1, y2: height ~/ 4, color: img.ColorRgb8(20, 20, 20));
    return Uint8List.fromList(img.encodeJpg(image, quality: 95));
  }

  img.Image decode(SheetEditResult result) => img.decodeImage(result.bytes)!;

  /// Mean luminance of a horizontal band, as a fraction of the image's height.
  double band(img.Image image, double from, double to) {
    var total = 0.0;
    var count = 0;
    for (var y = (from * image.height).round(); y < (to * image.height).round(); y++) {
      for (var x = 0; x < image.width; x += 4) {
        total += img.getLuminance(image.getPixel(x, y));
        count++;
      }
    }
    return total / count;
  }

  test('no edits at all returns the original bytes untouched', () async {
    final original = page();

    final out = await applySheetEdits(original, const SheetEdits(scannerLook: false));

    // Identity, and identical: re-encoding a photograph nobody edited would lose
    // quality for nothing.
    expect(out.bytes, same(original));
    expect(out.decoded, isTrue);
  });

  test('a quarter turn swaps the sides and moves the dark band to a side', () async {
    final out = await applySheetEdits(page(), const SheetEdits(quarterTurns: 1, scannerLook: false));

    final image = decode(out);
    expect(image.width, 600);
    expect(image.height, 400);
    // The band was across the top; a clockwise turn puts it down the right edge, so
    // no horizontal band is dark any more.
    expect(band(image, 0.0, 0.2), greaterThan(150));
  });

  test('four quarter turns come back to where it started', () async {
    final out = await applySheetEdits(page(), const SheetEdits(quarterTurns: 4, scannerLook: false));

    // 4 % 4 == 0, so this is the identity path and the bytes are the originals.
    expect(decode(out).width, 400);
    expect(band(decode(out), 0.0, 0.2), lessThan(80));
  });

  test('a crop keeps the region asked for, measured on the rotated image', () async {
    // The bottom three-quarters: the dark band should be gone.
    final out = await applySheetEdits(
      page(),
      const SheetEdits(crop: Rect.fromLTRB(0, 0.3, 1, 1), scannerLook: false),
    );

    final image = decode(out);
    expect(image.height, closeTo(600 * 0.7, 4));
    expect(image.width, 400);
    expect(band(image, 0.0, 0.3), greaterThan(150), reason: 'the dark band should have been cropped away');
  });

  test('a crop far too small to be a page is ignored rather than honoured', () async {
    // A stray drag must not send a postage stamp of a register.
    final out = await applySheetEdits(
      page(),
      const SheetEdits(crop: Rect.fromLTRB(0.5, 0.5, 0.52, 0.52), scannerLook: false),
    );

    expect(decode(out).width, 400, reason: 'the whole page should have been kept');
  });

  test('a crop touching the very edge stays inside the buffer', () async {
    final out = await applySheetEdits(
      page(),
      const SheetEdits(crop: Rect.fromLTRB(0, 0, 1, 1), scannerLook: false),
    );

    final image = decode(out);
    expect(image.width, lessThanOrEqualTo(400));
    expect(image.height, lessThanOrEqualTo(600));
  });

  test('the scanner look greys the page and lifts contrast', () async {
    final out = await applySheetEdits(page(), const SheetEdits(scannerLook: true));

    final image = decode(out);
    final pixel = image.getPixel(200, 500);
    // Grey: the three channels agree.
    expect((pixel.r - pixel.g).abs(), lessThan(4));
    expect((pixel.g - pixel.b).abs(), lessThan(4));
    // And the page is still a page — the lift must not crush the paper to white or
    // the ink to black, which is what would bury a pencil signature.
    expect(band(image, 0.4, 0.9), greaterThan(200));
    expect(band(image, 0.0, 0.2), lessThan(90));
  });

  test('rotate, crop and the look compose in one pass', () async {
    final out = await applySheetEdits(
      page(),
      const SheetEdits(quarterTurns: 1, crop: Rect.fromLTRB(0, 0, 0.5, 1), scannerLook: true),
    );

    final image = decode(out);
    // Rotated to 600x400, then the left half of that.
    expect(image.width, closeTo(300, 4));
    expect(image.height, closeTo(400, 4));
  });

  test('a file that is not an image is returned as it arrived', () async {
    // The screen reads this as "could not be opened" and asks for another. What it
    // must never do is throw: the photograph is the only copy.
    final rubbish = Uint8List.fromList(List<int>.filled(64, 7));

    final out = await applySheetEdits(rubbish, const SheetEdits(quarterTurns: 1));

    // Reported, not thrown and not silently identical — `compute` copies across the
    // isolate boundary, so the caller could never have detected this by instance.
    expect(out.decoded, isFalse);
    expect(out.bytes, same(rubbish));
  });
}
