import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/services/location_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import 'field_view.dart';
import 'form_session.dart';

/// `geo_point` capture (BUILD_PLAN 4.2, M-SYS-030, SAD §9.5).
///
/// The fix starts the moment the field appears and accuracy is shown as it
/// improves, because standing still watching a number tick down is the one
/// thing a worker can do to help it. Accepting is allowed at any accuracy —
/// at or under the schema's threshold it is the plain primary action, below
/// it becomes "Use anyway" and stores a degraded flag for the reviewer.
///
/// **No fix never blocks.** A community with no coordinates is still a
/// community; refusing the record would lose the whole visit.
class GeoPointField extends StatefulWidget {
  const GeoPointField({
    super.key,
    required this.session,
    required this.field,
    required this.scope,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;

  @override
  State<GeoPointField> createState() => _GeoPointFieldState();
}

class _GeoPointFieldState extends State<GeoPointField> {
  StreamSubscription<GeoFix>? _subscription;
  GeoAvailability? _availability;
  GeoFix? _best;
  var _searching = false;

  /// Contract §7: `accuracy_m` defaults to 50.
  int get _threshold => widget.field.constraints.accuracyM ?? 50;

  GeoFix? get _saved => GeoFix.fromPayload(widget.scope[widget.field.property]);

  bool get _savedIsDegraded =>
      GeoFix.isDegraded(widget.scope[widget.field.property]);

  @override
  void initState() {
    super.initState();
    // Auto-fix on open — but not over an answer already captured, which
    // would silently replace a good reading with a worse one.
    if (_saved == null) _start();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _searching = true;
      _best = null;
    });
    final availability = await widget.session.locations.ensureAvailable();
    if (!mounted) return;
    setState(() => _availability = availability);
    if (availability != GeoAvailability.ready) {
      setState(() => _searching = false);
      return;
    }

    await _subscription?.cancel();
    _subscription = widget.session.locations.watch().listen((fix) {
      if (!mounted) return;
      // Keep the best reading seen, not the latest — accuracy wanders.
      final best = _best;
      if (best == null || fix.accuracyM < best.accuracyM) {
        setState(() => _best = fix);
      }
    });
  }

  void _accept(GeoFix fix) {
    _subscription?.cancel();
    widget.session.write(
      widget.scope,
      widget.field,
      fix.toPayload(degraded: !fix.meets(_threshold)),
    );
    setState(() {
      _searching = false;
      _best = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FieldHeading(field: widget.field, hausa: hausa),
        // `geo` in the library is a card with a **rendered map** above this
        // readout, a pin on it, and the accuracy as a pill beside the
        // coordinates. Only the readout is built.
        //
        // The map is a scope decision, not an oversight: this app has no map
        // dependency, no tile source, and no offline tile store — and a field
        // app whose whole premise is working without signal cannot show a map
        // that needs one. Adding it means a package, a licence-audit pass, tile
        // storage inside the 500 MB media budget (M-SYS-031), and a decision
        // about what to draw when the tiles are not cached. Recorded in
        // docs/figma/COVERAGE.md rather than half-built.
        Container(
          padding: const EdgeInsets.all(AppSpacing.pinGap),
          decoration: BoxDecoration(
            color: AppColors.surfaceCard,
            borderRadius: BorderRadius.circular(AppSpacing.radiusCardLarge),
            border: Border.all(
                color: AppColors.outlineFaint,
                width: AppSpacing.strokeHairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _body(context, l10n, textTheme),
          ),
        ),
      ],
    );
  }

  List<Widget> _body(
    BuildContext context,
    AppLocalizations l10n,
    TextTheme textTheme,
  ) {
    final saved = _saved;
    if (saved != null) {
      return [
        Row(
          children: [
            // `noticeSettled` for a good fix, not the teal that means *sent*
            // (M-UI-005). A stored coordinate is settled on the device; nothing
            // about it has reached the server. `statusAttention` stays on the
            // degraded case because red is the app-wide colour of a refusal
            // (it is wired to ThemeData.error and is deliberately not policed).
            // Swept 2026-08-03, Phase 12.4.
            //
            // The design puts the accuracy in a status-tinted pill — amber for
            // a weak fix. Not adopted: amber means "waiting to send" and a GPS
            // reading is not a sync state, which is the same reason this file
            // was swept once already.
            Icon(
              _savedIsDegraded
                  ? Icons.gps_not_fixed_rounded
                  : Icons.gps_fixed_rounded,
              size: 18,
              color: _savedIsDegraded
                  ? AppColors.statusAttention
                  : AppColors.noticeSettled,
            ),
            const SizedBox(width: AppSpacing.tightGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.geoCaptured, style: AppTextStyles.cardTitle),
                  // Coordinates read as one line of data, as the design sets
                  // them — bold, ink, not muted body copy. They are the answer
                  // this field exists to give.
                  Text(
                    '${saved.latitude.toStringAsFixed(5)}, '
                    '${saved.longitude.toStringAsFixed(5)} · '
                    '${l10n.geoAccuracy(saved.accuracyM.round())}',
                    style: AppTextStyles.labelStrong
                        .copyWith(color: AppColors.ink),
                  ),
                  if (_savedIsDegraded)
                    Text(
                      l10n.geoDegraded,
                      style: AppTextStyles.helper
                          .copyWith(color: AppColors.statusAttention),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.s),
        OutlinedButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.refresh_rounded),
          label: Text(l10n.geoRecapture),
        ),
      ];
    }

    switch (_availability) {
      case GeoAvailability.serviceDisabled:
        return _problem(l10n.geoServiceOff, l10n.geoRetry, _start, textTheme);
      case GeoAvailability.denied:
        return _problem(
            l10n.geoPermissionDenied, l10n.geoRetry, _start, textTheme);
      case GeoAvailability.deniedForever:
        return _problem(
          l10n.geoPermissionDenied,
          l10n.geoOpenSettings,
          widget.session.locations.openPermissionSettings,
          textTheme,
        );
      case GeoAvailability.ready:
      case null:
        break;
    }

    final best = _best;
    if (best == null) {
      return [
        Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: _searching
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : const Icon(Icons.location_searching_rounded,
                      color: AppColors.inkMuted),
            ),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Text(
                _searching ? l10n.geoFinding : l10n.geoNoFix,
                style: textTheme.bodyLarge,
              ),
            ),
          ],
        ),
        if (!_searching) ...[
          const SizedBox(height: AppSpacing.s),
          OutlinedButton.icon(
            onPressed: _start,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(l10n.geoRetry),
          ),
        ],
      ];
    }

    final good = best.meets(_threshold);
    return [
      Row(
        children: [
          Icon(
            good ? Icons.gps_fixed_rounded : Icons.gps_not_fixed_rounded,
            color: good ? AppColors.noticeSettled : AppColors.statusAttention,
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Text(
              l10n.geoAccuracy(best.accuracyM.round()),
              style: textTheme.titleMedium,
            ),
          ),
        ],
      ),
      if (!good) ...[
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.geoWaitingForAccuracy(_threshold),
          style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
        ),
      ],
      const SizedBox(height: AppSpacing.s),
      FilledButton.icon(
        onPressed: () => _accept(best),
        icon: Icon(good ? Icons.check_rounded : Icons.warning_amber_rounded),
        label: Text(good ? l10n.geoAccept : l10n.geoUseAnyway),
      ),
    ];
  }

  List<Widget> _problem(
    String message,
    String action,
    VoidCallback onPressed,
    TextTheme textTheme,
  ) => [
    Text(message, style: textTheme.bodyLarge),
    const SizedBox(height: AppSpacing.s),
    OutlinedButton(onPressed: onPressed, child: Text(action)),
  ];
}
