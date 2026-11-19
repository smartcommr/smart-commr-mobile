import 'package:flutter/material.dart';

import '../../../l10n/gen/app_localizations.dart';
import '../../data/geo_repository.dart';
import '../../theme/app_spacing.dart';
import 'picker_row.dart';

/// The user's current position in the geo hierarchy. Codes are reference
/// codes (server-authoritative); child levels reset when a parent changes.
@immutable
class GeoSelection {
  const GeoSelection({this.state, this.lga, this.ward, this.settlement});

  final GeoOption? state;
  final GeoOption? lga;
  final GeoOption? ward;
  final GeoOption? settlement;

  GeoSelection copyWith({
    GeoOption? state,
    GeoOption? lga,
    GeoOption? ward,
    GeoOption? settlement,
  }) =>
      GeoSelection(
        state: state ?? this.state,
        lga: lga ?? this.lga,
        ward: ward ?? this.ward,
        settlement: settlement ?? this.settlement,
      );
}

/// Cascading state → LGA → ward → settlement picker (M-SYS-041).
///
/// Each level is a ≥56 dp row opening a searchable, offline-complete list
/// from the reference mirrors — the design system's sanctioned use of
/// "dropdowns as a last resort" for long reference lists. Child levels are
/// disabled until their parent is chosen and reset when it changes.
/// The picker offers rows by their natural key and reads the chosen row back
/// out of the same query — so the selection keeps the server entity id the
/// answer must carry, not just the label the worker tapped.
Future<List<PickOption>> _offer(Future<List<GeoOption>> rows) async =>
    [for (final r in await rows) (value: r.code, name: r.name)];

Future<GeoOption?> _resolve(
  Future<List<GeoOption>> rows,
  PickOption picked,
) async =>
    (await rows).where((r) => r.code == picked.value).firstOrNull;

class GeoPickerField extends StatelessWidget {
  const GeoPickerField({
    super.key,
    required this.repository,
    required this.value,
    required this.onChanged,
    this.includeSettlement = true,
  });

  final GeoRepository repository;
  final GeoSelection value;
  final ValueChanged<GeoSelection> onChanged;
  final bool includeSettlement;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PickerRow(
          icon: Icons.place_outlined,
          label: l10n.geoState,
          selectionLabel: value.state?.name,
          enabled: true,
          load: () => _offer(repository.states()),
          onPicked: (o) async => onChanged(
              GeoSelection(state: await _resolve(repository.states(), o))),
        ),
        const SizedBox(height: AppSpacing.s),
        PickerRow(
          icon: Icons.place_outlined,
          label: l10n.geoLga,
          selectionLabel: value.lga?.name,
          enabled: value.state != null,
          load: () => _offer(repository.lgasOf(value.state!.code)),
          onPicked: (o) async => onChanged(GeoSelection(
                state: value.state,
                lga: await _resolve(repository.lgasOf(value.state!.code), o),
              )),
        ),
        const SizedBox(height: AppSpacing.s),
        PickerRow(
          icon: Icons.place_outlined,
          label: l10n.geoWard,
          selectionLabel: value.ward?.name,
          enabled: value.lga != null,
          load: () => _offer(repository.wardsOf(value.lga!.code)),
          onPicked: (o) async => onChanged(GeoSelection(
                state: value.state,
                lga: value.lga,
                ward: await _resolve(repository.wardsOf(value.lga!.code), o),
              )),
        ),
        if (includeSettlement) ...[
          const SizedBox(height: AppSpacing.s),
          PickerRow(
            icon: Icons.place_outlined,
            label: l10n.geoSettlement,
            selectionLabel: value.settlement?.name,
            enabled: value.ward != null,
            load: () => _offer(repository.settlementsOf(value.ward!.code)),
            onPicked: (o) async => onChanged(value.copyWith(
                  settlement:
                      await _resolve(repository.settlementsOf(value.ward!.code), o),
                )),
          ),
        ],
      ],
    );
  }
}
