import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../security/pin_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';

/// Big-target PIN keypad (M-SYS-041): 64 dp+ keys, haptic tick per press,
/// filled-dot progress, backspace. Calls [onCompleted] when [PinService
/// .pinLength] digits are in, then clears itself for the next entry.
const _keyCell = 63.0;

class PinPad extends StatefulWidget {
  const PinPad({super.key, required this.onCompleted});

  final ValueChanged<String> onCompleted;

  @override
  State<PinPad> createState() => PinPadState();
}

class PinPadState extends State<PinPad> {
  var _entered = '';

  /// Lock/setup screens clear the pad after a rejected or mismatched PIN.
  void clear() => setState(() => _entered = '');

  void _press(String digit) {
    if (_entered.length >= PinService.pinLength) return;
    HapticFeedback.selectionClick();
    setState(() => _entered += digit);
    if (_entered.length == PinService.pinLength) {
      final pin = _entered;
      widget.onCompleted(pin);
    }
  }

  void _backspace() {
    if (_entered.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() => _entered = _entered.substring(0, _entered.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < PinService.pinLength; i++)
              Container(
                width: AppSpacing.pinDot,
                height: AppSpacing.pinDot,
                margin: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.chipGap),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  // Filled navy vs filled grey, rather than filled vs hollow.
                  // At 15 dp a hollow ring and a filled dot are hard to
                  // distinguish at a glance in sun; two solid fills are not.
                  color: i < _entered.length
                      ? AppColors.ctaPrimary
                      : AppColors.surfaceDim,
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sectionGap),
        // Columns share the available width rather than claiming a fixed one.
        //
        // They used to be fixed at 108 dp, which is 324 across three — eight
        // more than the 316 dp the design's keypad occupies inside a 360 dp
        // screen's 22 dp gutters. On hardware that produced a literal
        // "RIGHT OVERFLOWED BY 8.0 PIXELS" stripe over the keypad. No widget
        // test caught it, because the lock screen is an Overlay above the
        // Navigator and is not on the route walk the layout suites drive.
        //
        // Expanded is the fix and also the better answer: a keypad that divides
        // whatever width it is given cannot overflow on a narrower handset
        // either, which fixed dimensions would only have deferred.
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(children: [for (final d in row) Expanded(child: _key(d))]),
        Row(
          children: [
            const Expanded(child: SizedBox(height: _keyCell)),
            Expanded(child: _key('0')),
            Expanded(
              child: SizedBox(
                height: _keyCell,
                child: IconButton(
                  onPressed: _backspace,
                  icon: const Icon(Icons.backspace_outlined, size: 22),
                  color: AppColors.ink,
                  tooltip: MaterialLocalizations.of(context)
                      .deleteButtonTooltip,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _key(String digit) {
    // The key face is the design's 52 dp tall; the cell around it is taller so
    // the *target* clears the touch floor with the gap included. Sizing the
    // face to the target instead would leave the keys touching each other,
    // which is how a thumb hits two at once.
    return SizedBox(
      height: _keyCell,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.chipGap - 2,
          vertical: AppSpacing.chipGap - 2,
        ),
        child: Material(
          color: AppColors.surfaceCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
            side: const BorderSide(
                color: AppColors.outlineFaint,
                width: AppSpacing.strokeHairline),
          ),
          child: InkWell(
            onTap: () => _press(digit),
            borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
            child: Center(
              child: Text(
                digit,
                // Inter, not the mono ramp: these are single glyphs that never
                // change width, so tabular figures buy nothing here.
                style: AppTextStyles.keypadDigit
                    .copyWith(color: AppColors.ink),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
