import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../core/media/sheet_edits.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';

/// Look at the sheet before it goes (phase 20).
///
/// Until now a photograph was queued the instant the picker returned, so the first
/// time anyone saw whether the rows were readable was a reviewer on the web, hours
/// later and with no way to ask for another. The worker is standing next to the paper;
/// this is the only moment a bad photograph is cheap to fix.
///
/// Three edits, and each is here for a reason rather than for completeness:
///
///   * **rotate** — a sheet photographed sideways is legible to a person and much
///     less so to a vision model reading a table;
///   * **crop** — cutting the desk out of the frame stops the model spending its
///     context on furniture (phase 23 measured 3411 tokens for image and prompt
///     before a single cell, and its first live run died on truncated JSON);
///   * **sharpen** — grey with a contrast lift, because most sheets are photographed
///     indoors. A toggle, not a rule: the server lifts contrast again, and stacking
///     both can bury a pencil signature.
///
/// **Page detection is not here**, and that was a decision (2026-09-09): every
/// on-device scanner wraps a native edge detector, and the mature one wraps Google's
/// ML Kit — a proprietary binary in an app organizations build for themselves. The
/// server already runs OpenCV, so it finds the page corners and squares the
/// perspective. What is left here is the half that needs a person's eye.
class SheetReviewScreen extends StatefulWidget {
  const SheetReviewScreen({super.key, required this.bytes});

  /// The photograph exactly as the picker returned it. Never mutated: every preview
  /// is rendered from these bytes, so the worker can always get back to what they
  /// actually took.
  final Uint8List bytes;

  @override
  State<SheetReviewScreen> createState() => _SheetReviewScreenState();
}

class _SheetReviewScreenState extends State<SheetReviewScreen> {
  SheetEdits _edits = const SheetEdits();
  Uint8List? _preview;
  bool _rendering = false;
  bool _cropping = false;
  bool _unreadable = false;

  /// The crop rect while the worker is dragging it, in fractions of the image.
  Rect _draft = const Rect.fromLTRB(0.04, 0.04, 0.96, 0.96);

  @override
  void initState() {
    super.initState();
    _render();
  }

  Future<void> _render() async {
    setState(() => _rendering = true);
    // The crop is applied to the *preview* only once the worker has finished
    // dragging: re-encoding on every pixel of a drag would make the handles lag
    // behind the finger, which reads as the app being broken rather than busy.
    final result = await applySheetEdits(widget.bytes, _edits);
    if (!mounted) return;
    setState(() {
      _preview = result.bytes;
      _rendering = false;
      _unreadable = !result.decoded;
    });
  }

  void _rotate() {
    // Rotating invalidates a crop measured against the old orientation, so it goes.
    // Silently keeping it would move the kept region a quarter turn away from what
    // the worker had chosen.
    setState(() => _edits = _edits.copyWith(quarterTurns: (_edits.quarterTurns + 1) % 4, clearCrop: true));
    _render();
  }

  void _toggleScannerLook(bool on) {
    setState(() => _edits = _edits.copyWith(scannerLook: on));
    _render();
  }

  void _startCrop() {
    setState(() {
      _draft = _edits.crop ?? const Rect.fromLTRB(0.04, 0.04, 0.96, 0.96);
      _cropping = true;
    });
  }

  void _commitCrop() {
    setState(() {
      _edits = _edits.copyWith(crop: _draft);
      _cropping = false;
    });
    _render();
  }

  void _resetCrop() {
    setState(() {
      _edits = _edits.copyWith(clearCrop: true);
      _cropping = false;
    });
    _render();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final preview = _preview;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.sheetReviewTitle)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m, vertical: AppSpacing.s),
            child: Text(
              _cropping ? l10n.sheetReviewCropHint : l10n.sheetReviewBody,
              style: theme.textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
            ),
          ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.all(AppSpacing.m),
              decoration: BoxDecoration(
                color: AppColors.surfaceDim,
                borderRadius: BorderRadius.circular(AppSpacing.s),
                border: Border.all(color: AppColors.outlineFaint),
              ),
              // A file that could not be decoded is *not* handed to `Image.memory`.
              // Showing the message beside a broken image was the first cut, and it
              // threw "Invalid image data" out of the codec on every frame — a
              // logged exception for a case the screen already understands.
              child: _unreadable
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.l),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(Icons.broken_image_rounded, size: 40, color: AppColors.inkFaint),
                            const SizedBox(height: AppSpacing.s),
                            Text(
                              l10n.sheetReviewUnreadable,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(color: AppColors.statusAttention),
                            ),
                          ],
                        ),
                      ),
                    )
                  : preview == null
                  ? const Center(child: CircularProgressIndicator.adaptive())
                  : _cropping
                      // The crop overlay is measured against the *uncropped* image, so
                      // a second crop widens as well as narrows.
                      ? _CropOverlay(
                          bytes: widget.bytes,
                          rect: _draft,
                          onChanged: (rect) => setState(() => _draft = rect),
                        )
                      : Stack(
                          fit: StackFit.expand,
                          children: [
                            // Pinch-zoom to inspect a row, which is the whole point of
                            // showing it at all on a 5-inch screen.
                            InteractiveViewer(
                              maxScale: 6,
                              child: Center(child: Image.memory(preview, fit: BoxFit.contain, gaplessPlayback: true)),
                            ),
                            if (_rendering)
                              const Positioned(
                                top: AppSpacing.s,
                                right: AppSpacing.s,
                                child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator.adaptive(strokeWidth: 2)),
                              ),
                          ],
                        ),
            ),
          ),
          _Tools(
            cropping: _cropping,
            hasCrop: _edits.crop != null,
            scannerLook: _edits.scannerLook,
            onRotate: _rotate,
            onCrop: _startCrop,
            onCropDone: _commitCrop,
            onCropReset: _resetCrop,
            onScannerLook: _toggleScannerLook,
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.m, 0, AppSpacing.m, AppSpacing.m),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      // Pops with null: the caller reopens the picker, so "take
                      // another" means another photograph rather than a dead end.
                      onPressed: _rendering ? null : () => Navigator.of(context).pop(),
                      child: Text(l10n.sheetReviewRetake),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _rendering || _cropping || _unreadable || preview == null ? null : () => Navigator.of(context).pop(preview),
                      icon: const Icon(Icons.send_rounded),
                      label: Text(_rendering ? l10n.sheetReviewWorking : l10n.sheetReviewSend),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Tools extends StatelessWidget {
  const _Tools({
    required this.cropping,
    required this.hasCrop,
    required this.scannerLook,
    required this.onRotate,
    required this.onCrop,
    required this.onCropDone,
    required this.onCropReset,
    required this.onScannerLook,
  });

  final bool cropping;
  final bool hasCrop;
  final bool scannerLook;
  final VoidCallback onRotate;
  final VoidCallback onCrop;
  final VoidCallback onCropDone;
  final VoidCallback onCropReset;
  final ValueChanged<bool> onScannerLook;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (cropping) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m),
        child: Row(
          children: [
            Expanded(child: OutlinedButton(onPressed: onCropReset, child: Text(l10n.sheetReviewCropReset))),
            const SizedBox(width: AppSpacing.s),
            Expanded(child: FilledButton(onPressed: onCropDone, child: Text(l10n.sheetReviewCropDone))),
          ],
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onRotate,
                  icon: const Icon(Icons.rotate_90_degrees_cw_rounded),
                  label: Text(l10n.sheetReviewRotate),
                ),
              ),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onCrop,
                  icon: Icon(hasCrop ? Icons.crop_rounded : Icons.crop_free_rounded),
                  label: Text(l10n.sheetReviewCrop),
                ),
              ),
            ],
          ),
        ),
        SwitchListTile.adaptive(
          value: scannerLook,
          onChanged: onScannerLook,
          title: Text(l10n.sheetReviewScannerLook),
          subtitle: Text(l10n.sheetReviewScannerLookHint),
          dense: true,
        ),
      ],
    );
  }
}

/// The image with a draggable rectangle over it.
///
/// A rectangle and not a free quadrilateral on purpose: squaring up a trapezoid is
/// the server's job now, and four independent corners on a phone-sized preview are
/// fiddly enough to make a worker give up on cropping at all.
class _CropOverlay extends StatelessWidget {
  const _CropOverlay({required this.bytes, required this.rect, required this.onChanged});

  final Uint8List bytes;
  final Rect rect;
  final ValueChanged<Rect> onChanged;

  /// Half the handle's touch target, and the floor on the rect's own size, so the
  /// two edges can never be dragged past each other into an inverted rect.
  static const double _handle = AppSpacing.touchMin / 2;
  static const double _minSide = 0.08;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final box = Rect.fromLTRB(rect.left * width, rect.top * height, rect.right * width, rect.bottom * height);

        void drag(Offset delta, {bool left = false, bool top = false, bool right = false, bool bottom = false}) {
          var next = box;
          if (left) next = Rect.fromLTRB((next.left + delta.dx).clamp(0.0, next.right - _minSide * width), next.top, next.right, next.bottom);
          if (top) next = Rect.fromLTRB(next.left, (next.top + delta.dy).clamp(0.0, next.bottom - _minSide * height), next.right, next.bottom);
          if (right) next = Rect.fromLTRB(next.left, next.top, (next.right + delta.dx).clamp(next.left + _minSide * width, width), next.bottom);
          if (bottom) next = Rect.fromLTRB(next.left, next.top, next.right, (next.bottom + delta.dy).clamp(next.top + _minSide * height, height));
          onChanged(Rect.fromLTRB(next.left / width, next.top / height, next.right / width, next.bottom / height));
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            Center(child: Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true)),
            // Dim what is being discarded, so the kept region reads as the choice.
            Positioned.fill(child: CustomPaint(painter: _CropPainter(box))),
            for (final (dx, dy, cursor) in [
              (box.left, box.top, (left: true, top: true, right: false, bottom: false)),
              (box.right, box.top, (left: false, top: true, right: true, bottom: false)),
              (box.right, box.bottom, (left: false, top: false, right: true, bottom: true)),
              (box.left, box.bottom, (left: true, top: false, right: false, bottom: true)),
            ])
              Positioned(
                left: dx - _handle,
                top: dy - _handle,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => drag(d.delta, left: cursor.left, top: cursor.top, right: cursor.right, bottom: cursor.bottom),
                  child: Container(
                    width: AppSpacing.touchMin,
                    height: AppSpacing.touchMin,
                    alignment: Alignment.center,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _CropPainter extends CustomPainter {
  const _CropPainter(this.box);

  final Rect box;

  @override
  void paint(Canvas canvas, Size size) {
    final shade = Paint()..color = Colors.black.withValues(alpha: 0.45);
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Offset.zero & size),
        Path()..addRect(box),
      ),
      shade,
    );
    canvas.drawRect(
      box,
      Paint()
        ..color = AppColors.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.box != box;
}
