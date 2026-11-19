import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;

/// What the worker chose to do to a photographed sheet before sending it.
///
/// A value rather than a mutated buffer, so the review screen can re-render the
/// preview from the original bytes on every change: applying edits cumulatively
/// would make two rotations and a crop unrepeatable, and there would be no way back
/// to the photograph as taken.
class SheetEdits {
  const SheetEdits({
    this.quarterTurns = 0,
    this.crop,
    this.scannerLook = true,
  });

  /// Clockwise quarter turns, 0–3.
  final int quarterTurns;

  /// The kept region, in **fractions of the rotated image** (0–1 on both axes), or
  /// null for the whole page. Fractions rather than pixels because the preview is
  /// laid out at whatever size the screen allows, and a rect measured there has to
  /// survive being applied to the full-resolution bytes.
  final Rect? crop;

  /// Grayscale plus a contrast lift, so a dim indoor photograph reads like a scan.
  ///
  /// On by default because most sheets are photographed indoors, and a toggle
  /// because it is not always right: the server applies CLAHE of its own, and
  /// stacking another lift on a faint pencil signature can bury it. The worker sees
  /// the effect in the preview before they decide.
  final bool scannerLook;

  bool get isIdentity => quarterTurns == 0 && crop == null && !scannerLook;

  SheetEdits copyWith({int? quarterTurns, Rect? crop, bool? scannerLook, bool clearCrop = false}) => SheetEdits(
        quarterTurns: quarterTurns ?? this.quarterTurns,
        crop: clearCrop ? null : (crop ?? this.crop),
        scannerLook: scannerLook ?? this.scannerLook,
      );
}

/// The bytes to send, and whether they are the edited ones.
///
/// A result object rather than bytes alone because the caller has to be able to tell
/// "unchanged, nothing was asked of it" from "unchanged, this file is not a
/// photograph" — and it cannot do that by comparing instances: `compute` copies its
/// payload across the isolate boundary, so the returned list is never the one that
/// went in. A first cut used `identical()` and the check was silently always false.
class SheetEditResult {
  const SheetEditResult(this.bytes, {required this.decoded});

  final Uint8List bytes;

  /// False when the bytes could not be read as an image at all. The bytes are then
  /// the originals — losing the only copy of a photograph is never the right answer.
  final bool decoded;
}

/// [edits] applied to [bytes], as JPEG. Runs on a background isolate.
///
/// Off the UI thread because it is not cheap: decoding a 2000 px JPEG, warping it and
/// re-encoding takes long enough on the handsets this app targets to drop frames, and
/// it happens while the worker is looking at the preview.
Future<SheetEditResult> applySheetEdits(Uint8List bytes, SheetEdits edits) async {
  if (edits.isIdentity) return SheetEditResult(bytes, decoded: true);
  final edited = await compute(_apply, _Job(bytes, edits.quarterTurns, edits.crop, edits.scannerLook));
  return edited == null ? SheetEditResult(bytes, decoded: false) : SheetEditResult(edited, decoded: true);
}

class _Job {
  const _Job(this.bytes, this.quarterTurns, this.crop, this.scannerLook);

  final Uint8List bytes;
  final int quarterTurns;
  final Rect? crop;
  final bool scannerLook;
}

/// Null when the bytes are not an image. The caller sends the originals in that
/// case — the same rule the server's preprocessor follows: a worse image is a worse
/// extraction, which the reviewer already brackets, whereas losing the sheet is
/// losing the sheet.
Uint8List? _apply(_Job job) {
  final decoded = img.decodeImage(job.bytes);
  if (decoded == null) return null;

  var image = decoded;
  if (job.quarterTurns % 4 != 0) {
    image = img.copyRotate(image, angle: (job.quarterTurns % 4) * 90);
  }

  final crop = job.crop;
  if (crop != null) {
    // Rounded inward and clamped: a rect dragged to the very edge of a preview can
    // round to one pixel past the buffer, and `copyCrop` would carry the border.
    final x = (crop.left * image.width).round().clamp(0, image.width - 1);
    final y = (crop.top * image.height).round().clamp(0, image.height - 1);
    final width = (crop.width * image.width).round().clamp(1, image.width - x);
    final height = (crop.height * image.height).round().clamp(1, image.height - y);
    // A crop so small it cannot be a page is ignored rather than honoured — a
    // stray drag must not send a postage stamp of a register.
    if (width >= 64 && height >= 64) {
      image = img.copyCrop(image, x: x, y: y, width: width, height: height);
    }
  }

  if (job.scannerLook) {
    image = img.grayscale(image);
    // Gentle on purpose. The server runs CLAHE over this again, and the failure
    // mode of an aggressive lift is a pencil signature crushed to white.
    image = img.adjustColor(image, contrast: 1.25, brightness: 1.03);
  }

  return img.encodeJpg(image, quality: 88);
}
