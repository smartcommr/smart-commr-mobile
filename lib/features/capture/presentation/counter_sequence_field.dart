import 'package:flutter/material.dart';

import '../../../core/services/campaign_crosschecks.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/counter_stepper.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import '../domain/visible_when.dart';
import 'field_view.dart';
import 'form_session.dart';

/// The `counter_sequence` appearance — REP-07's house-to-house tally and, since
/// backend phase 47, its out-of-house sites (M-REP-001, M-REP-010, FR-M-050,
/// contract §4).
///
/// **Why this is not a card list.** Every other repeatable in this app is a list
/// of things a worker returns to and edits: stakeholders, focus areas, vials. A
/// tally is not that. It is a few numbers per house, taken at the door, standing
/// up, while walking a settlement of eighty compounds — and the worker never goes
/// back. So the surface is not a list at all but **one card at a time**, filling
/// the screen, with the next one a swipe away:
///
/// * **Big steppers and nothing else on the fast path.** Every `integer` child with
///   appearance `stepper` is a 72 dp −/+ target — deliberately larger than the
///   48 dp floor because this is the one screen used one-handed, at speed, in sun
///   (M-UI-004, M-SYS-041). The v2 card carries six: under-5, immunized, zero-dose
///   0–11 and 12–59, absent, non-compliant.
/// * **The number is assigned, not typed.** The `item_label_field` child (`n`)
///   auto-increments from the previous card, so the sequence cannot develop a gap
///   or a duplicate. It is still *stored*, because the cross-check messages address
///   a household by its recorded number ("household 23").
/// * **Everything else unfolds below the steppers, only when it applies.** The
///   card's other children (the NC-1 reason, the head of household, a site's type)
///   render through the ordinary [FieldView] with the card as their scope, so the
///   document's `visible_when` decides when they appear — "Reason absent" exists
///   only once a child was recorded absent. Nothing here knows the field names.
/// * **A running-totals bar that never scrolls away**, one figure per stepper.
///
/// **The children-driven contract.** Since phase 47 the appearance is defined by
/// the children the document gives it, not by a fixed pair of properties; the
/// v1 document's two-stepper card is simply the smallest case. One rule from that
/// document is kept as a fallback even where it is not declared: `children_immunized`
/// is capped at the same card's `children_u5`. The v2 document says so with
/// `constraints.max_field`; the v1 document never did, and its captures still
/// deserve the ceiling the cross-check (`IMMUNIZED_EXCEEDS_U5`) would otherwise
/// only raise at Submit.
///
/// A cap is a ceiling, not a clamp: lowering the under-5 count on a household that
/// already recorded more immunized does **not** rewrite the immunized figure —
/// erasing a number somebody recorded is worse than showing that the two disagree,
/// so the pair is left inconsistent and the cross-check reports it on the card.
class CounterSequenceField extends StatefulWidget {
  const CounterSequenceField({
    super.key,
    required this.session,
    required this.field,
    required this.scope,
    this.sectionId = '',
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final String sectionId;

  /// The v1 document's implicit pair (see the class note).
  static const numberProperty = 'n';
  static const under5Property = 'children_u5';
  static const immunizedProperty = 'children_immunized';

  /// The two repeatables the tally's wording is tuned for; any other
  /// counter sequence gets the document's own labels.
  static const householdsProperty = 'households';
  static const sitesProperty = 'out_of_house_sites';

  /// Deliberately above the 48 dp accessibility floor (M-SYS-041).
  static const stepperSize = 72.0;

  @override
  State<CounterSequenceField> createState() => _CounterSequenceFieldState();
}

/// The chrome a counter sequence is never laid out in, measured once here so the
/// page box can be sized to the space that is actually left.
///
/// Constants rather than a `LayoutBuilder`: this sits inside a vertically
/// unbounded ListView, so a layout pass reports infinite height and tells us
/// nothing. These are the section screen's own furniture — see
/// `SectionHubScreen` and `BottomActionBar`.
const double _bottomActionBar = 96.0;
const double _totalsBar = 84.0;
const double _gutters = 48.0;

class _CounterSequenceFieldState extends State<CounterSequenceField> {
  final _pages = PageController();

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _items =>
      widget.session.itemsOf(widget.scope, widget.field);

  bool get _isHouseholds =>
      widget.field.property == CounterSequenceField.householdsProperty;
  bool get _isSites =>
      widget.field.property == CounterSequenceField.sitesProperty;

  /// The auto-numbered child: the document's `item_label_field`, else `n`.
  String get _numberProperty =>
      widget.field.itemLabelField ?? CounterSequenceField.numberProperty;

  /// The steppers, in document order.
  List<FieldSpec> get _steppers => [
        for (final child in widget.field.children)
          if (child.widget == FieldWidget.integer &&
              child.appearance == Appearance.stepper)
            child,
      ];

  /// Every other child — rendered under the steppers with the card as scope.
  List<FieldSpec> get _others => [
        for (final child in widget.field.children)
          if (child.property != _numberProperty &&
              !(child.widget == FieldWidget.integer &&
                  child.appearance == Appearance.stepper))
            child,
      ];

  /// The next card's number: one past the highest recorded so far.
  ///
  /// Highest rather than `length + 1` on purpose. A worker who deletes a
  /// mis-started household should not have the next one reuse its number — the
  /// register on paper does not, and a reviewer comparing the two would find two
  /// different "household 12".
  int get _nextNumber {
    var highest = 0;
    for (final item in _items) {
      final n = (item[_numberProperty] as num?)?.toInt();
      if (n != null && n > highest) highest = n;
    }
    return highest + 1;
  }

  void _addItem() {
    widget.session.addItem(widget.scope, widget.field, {
      _numberProperty: _nextNumber,
      for (final stepper in _steppers)
        stepper.property: stepper.constraints.min?.toInt() ?? 0,
    });
    // Animated rather than jumped: the page slides in from the right, which is
    // the whole affordance — "the next house is over there".
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _pages.animateToPage(
        _items.length - 1,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  void _write(int index, String property, int value) {
    final items = _items;
    if (index < 0 || index >= items.length) return;
    widget.session.replaceItem(widget.scope, widget.field, index, {
      ...items[index],
      property: value,
    });
  }

  /// A stepper's ceiling on one card: the document's `max`, else its `max_field`
  /// sibling, else the v1 pair's implicit rule (see the class note).
  int? _capFor(FieldSpec stepper, Map<String, dynamic> item) {
    final fixed = stepper.constraints.max?.toInt();
    if (fixed != null) return fixed;
    final sibling = stepper.constraints.maxField;
    if (sibling != null && sibling.isNotEmpty) {
      return (item[sibling] as num?)?.toInt();
    }
    if (stepper.property == CounterSequenceField.immunizedProperty &&
        _steppers.any(
            (s) => s.property == CounterSequenceField.under5Property)) {
      return (item[CounterSequenceField.under5Property] as num?)?.toInt() ?? 0;
    }
    return null;
  }

  /// What is wrong with one card, in the words the rule itself used — shown on
  /// the card it belongs to rather than gathered into a dialog at Submit, and
  /// only after Submit has been attempted (`showErrors`).
  String? _issueTextOf(
    Map<String, dynamic> item,
    int index, {
    required bool hausa,
    required AppLocalizations l10n,
  }) {
    final session = widget.session;
    if (!session.showErrors) return null;
    final missing = <String>[];
    final blockers = <String>[];
    for (final child in widget.field.children) {
      if (!isVisible(child.visibleWhen, item)) continue;
      if (session.validator.issuesForField(child, item).isNotEmpty) {
        missing.add(child.labelFor(hausa: hausa));
      }
      for (final augmentation in session.augmentations) {
        final blocker = augmentation.blocks(child, item, l10n);
        if (blocker != null) blockers.add(blocker);
      }
    }
    final fromServer = session.serverMessagesForItem(widget.field, index);
    if (missing.isEmpty && blockers.isEmpty && fromServer.isEmpty) return null;
    return [
      if (missing.isNotEmpty) '${l10n.validationRequired}: ${missing.join(', ')}',
      ...blockers,
      ...fromServer,
    ].join('\n');
  }

  int _sum(String property) {
    var total = 0;
    for (final item in _items) {
      total += (item[property] as num?)?.toInt() ?? 0;
    }
    return total;
  }

  bool _anyIssues(AppLocalizations l10n, bool hausa) {
    final items = _items;
    for (var i = 0; i < items.length; i++) {
      if (_issueTextOf(items[i], i, hausa: hausa, l10n: l10n) != null) {
        return true;
      }
    }
    return false;
  }

  /// Stable keys for the totals bar: the v1 slots keep their names so what a
  /// test or a screen reader learned still holds; new steppers use their property.
  static String _slotOf(String property) => switch (property) {
        CounterSequenceField.under5Property => 'under5',
        CounterSequenceField.immunizedProperty => 'immunized',
        _ => property,
      };

  String _cardTitle(int n, AppLocalizations l10n, bool hausa) {
    if (_isHouseholds) return l10n.tallyHouseholdN(n);
    if (_isSites) return l10n.tallySiteN(n);
    return '${widget.field.labelFor(hausa: hausa)} $n';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final items = _items;
    final steppers = _steppers;
    final others = _others;
    final label = widget.field.labelFor(hausa: hausa);

    if (items.isEmpty) {
      return _EmptyTally(
        label: label,
        actionLabel: _isHouseholds
            ? l10n.tallyStartFirst
            : _isSites
                ? l10n.tallyStartFirstSite
                : l10n.repeatableAdd(label),
        onStart: _addItem,
      );
    }

    final totals = <(String, String, int)>[
      (
        'houses',
        _isHouseholds
            ? l10n.tallyTotalHouses
            : _isSites
                ? l10n.tallyTotalSites
                : label,
        items.length,
      ),
      for (final stepper in steppers)
        (
          _slotOf(stepper.property),
          _totalLabel(stepper, l10n, hausa),
          _sum(stepper.property),
        ),
    ];

    // Height rather than Expanded: this lives inside the section's own ListView,
    // so an unbounded child would throw. Sized for the steppers this document
    // declares plus room for whatever unfolds under them, and the page itself
    // scrolls if a long reason list still does not fit.
    //
    // **The ceiling is the space actually left on screen, not a fraction of the
    // whole screen.** `screen * 0.78` counted the status bar, the app bar, the
    // totals bar above and the action bar below as if this field could be laid
    // out in them, so on a real handset the box ended *underneath* the Next
    // button. Whatever sat in that overhang could not be reached: the card
    // scrolls its own content, but its last pixels were never on screen to
    // scroll to.
    //
    // Seen on an Infinix X6837 walking REP-07's House-to-house section — the
    // card scrolled once and then stopped with "Non-compliant children" still
    // unreachable. Sizing the box to the space that remains puts its bottom
    // above the action bar, so the card's own scroll view can actually reach the
    // end of the card.
    //
    // This is a guard, not the whole story: on that handset the totals bar was
    // itself taking a quarter of the screen, because two of its labels are long
    // enough to wrap onto rows of their own. Shortening them is a published-
    // document change and buys back more room than this does. Both are wanted —
    // this one keeps the last control reachable however long the labels get.
    final media = MediaQuery.of(context);
    // What this field is *not* laid out in: the system bars, the section's app
    // bar, its bottom action bar, the list's own padding, and the totals bar
    // this widget itself puts above the pages.
    const chrome = kToolbarHeight + _bottomActionBar + _totalsBar + _gutters;
    final available =
        media.size.height - media.padding.vertical - chrome;
    final visibleOthers = items.fold<int>(0, (most, item) {
      final count = others.where((c) => isVisible(c.visibleWhen, item)).length;
      return count > most ? count : most;
    });
    final wanted = 96.0 +
        steppers.length * 92.0 +
        visibleOthers * 84.0 +
        (_anyIssues(l10n, hausa) ? 100.0 : 0.0);
    // A floor still applies: on a very short screen a box too small to hold one
    // stepper is worse than one the section has to scroll to.
    final height = wanted.clamp(320.0, available < 320.0 ? 320.0 : available);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Bounded height means the section handed this field the screen (see
        // `SectionEditorScreen._fillsTheScreen`): take whatever is left after
        // the totals bar, exactly, and let the card's own scroll view deal with
        // a card taller than that. No estimate, so nothing can end up under the
        // action bar.
        //
        // Unbounded means we are inside a list and something has to name a
        // number — [height] above, the estimate every other counter sequence
        // still uses.
        final page = PageView.builder(
            controller: _pages,
            // One past the end: the last page is "add the next card", so the
            // swipe that advances and the button that adds are the same gesture.
            itemCount: items.length + 1,
            itemBuilder: (context, index) {
              if (index == items.length) {
                return _AddNextPage(
                  number: _nextNumber,
                  label: _isHouseholds
                      ? l10n.tallyNextHousehold
                      : _isSites
                          ? l10n.tallyNextSite
                          : l10n.repeatableAdd(label),
                  onAdd: _addItem,
                );
              }
              final item = items[index];
              final n = (item[_numberProperty] as num?)?.toInt() ?? index + 1;
              return _ItemPage(
                title: _cardTitle(n, l10n, hausa),
                position: l10n.tallyPosition(index + 1, items.length),
                mark: _isHouseholds
                    ? householdMark(item.cast<String, Object?>()).join(' ')
                    : '',
                steppers: [
                  for (final stepper in steppers)
                    (
                      stepper.labelFor(hausa: hausa).isEmpty
                          ? _fallbackLabel(stepper.property, l10n)
                          : stepper.labelFor(hausa: hausa),
                      (item[stepper.property] as num?)?.toInt() ??
                          stepper.constraints.min?.toInt() ??
                          0,
                      stepper.constraints.min?.toInt() ?? 0,
                      _capFor(stepper, item),
                      (int value) => _write(index, stepper.property, value),
                    ),
                ],
                others: [
                  for (final child in others)
                    FieldView(
                      key: ValueKey('tally-$index-${child.id}'),
                      session: widget.session,
                      field: child,
                      scope: item,
                      sectionId: widget.sectionId,
                    ),
                ],
                issues: _issueTextOf(item, index, hausa: hausa, l10n: l10n),
              );
            },
          );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TotalsBar(totals: totals),
            const SizedBox(height: AppSpacing.m),
            if (constraints.hasBoundedHeight)
              Expanded(child: page)
            else
              SizedBox(height: height, child: page),
          ],
        );
      },
    );
  }

  String _totalLabel(FieldSpec stepper, AppLocalizations l10n, bool hausa) {
    switch (stepper.property) {
      case CounterSequenceField.under5Property:
        return l10n.tallyTotalUnder5;
      case CounterSequenceField.immunizedProperty:
        return l10n.tallyTotalImmunized;
    }
    final own = stepper.labelFor(hausa: hausa);
    return own.isEmpty ? stepper.property : own;
  }

  /// The ARB string is only the fallback for a document that omits a label.
  String _fallbackLabel(String property, AppLocalizations l10n) =>
      switch (property) {
        CounterSequenceField.under5Property => l10n.tallyUnder5,
        CounterSequenceField.immunizedProperty => l10n.tallyImmunized,
        _ => property,
      };
}

/// Cards recorded, and one figure per stepper, pinned above the pages.
/// The running totals — **collapsed by default**, behind a "Summary" header.
///
/// It used to be an always-open bar, on the reasoning that a figure you have to
/// ask for is a figure nobody checks. On a real handset that cost too much: with
/// six or seven figures and labels long enough to wrap, it took a quarter of the
/// screen, and what it took came straight out of the card below it — a worker
/// walking REP-07's house-to-house section could not reach the last stepper.
///
/// Collapsed, the totals are one tap away and the card gets the screen. The tap
/// is the right trade for this surface in particular: the tally is filled at a
/// door, one household at a time, and the running totals are a thing a worker
/// checks between houses rather than while counting one.
class _TotalsBar extends StatefulWidget {
  const _TotalsBar({required this.totals});

  /// (slot, label, value) — the slot is the stable key a test addresses.
  final List<(String, String, int)> totals;

  @override
  State<_TotalsBar> createState() => _TotalsBarState();
}

class _TotalsBarState extends State<_TotalsBar> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.m,
        vertical: AppSpacing.s,
      ),
      decoration: BoxDecoration(
        color: AppColors.primaryContainer,
        borderRadius: BorderRadius.circular(AppSpacing.s),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The whole header is the target, not just the chevron: this is the
          // one screen used one-handed at speed (M-SYS-041).
          InkWell(
            key: const ValueKey('tally-summary-toggle'),
            onTap: () => setState(() => _open = !_open),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.tallySummary,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: AppColors.onPrimaryContainer),
                  ),
                ),
                Icon(
                  _open
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  color: AppColors.onPrimaryContainer,
                ),
              ],
            ),
          ),
          if (_open) ...[
            const SizedBox(height: AppSpacing.s),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              runSpacing: AppSpacing.s,
              spacing: AppSpacing.m,
              children: [
                for (final (slot, label, value) in widget.totals)
                  _Total(slot: slot, label: label, value: value),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Total extends StatelessWidget {
  const _Total({
    required this.slot,
    required this.label,
    required this.value,
  });

  /// Which total this is. Carried so the value gets a stable key: a test
  /// matching the digits alone also matches a stepper's value and the "1 of 1"
  /// position line, which is how a mutated totals bar once passed.
  final String slot;

  final String label;
  final int value;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      label: '$label: $value',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text('$value',
              key: ValueKey('tally-total-$slot'),
              style: textTheme.titleLarge
                  ?.copyWith(color: AppColors.onPrimaryContainer)),
          Text(label,
              textAlign: TextAlign.center,
              style: textTheme.labelSmall
                  ?.copyWith(color: AppColors.onPrimaryContainer)),
        ],
      ),
    );
  }
}

/// One card, filling the page: the steppers, then whatever the document unfolds
/// under them, then the card's own issues.
class _ItemPage extends StatelessWidget {
  const _ItemPage({
    required this.title,
    required this.position,
    required this.mark,
    required this.steppers,
    required this.others,
    required this.issues,
  });

  final String title;
  final String position;

  /// The paper's derived sign (√ R N Rx —), empty when there is none to show.
  final String mark;

  /// (label, value, min, max, onChanged) per stepper, in document order.
  final List<(String, int, int, int?, ValueChanged<int>)> steppers;
  final List<Widget> others;

  /// Why this card is not acceptable yet, or null when it is fine.
  final String? issues;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final flagged = mark.contains(HouseholdMark.revisit) ||
        mark.contains(HouseholdMark.noncompliance);
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: textTheme.titleMedium)),
              if (mark.isNotEmpty) ...[
                Container(
                  key: const ValueKey('tally-mark'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.s,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: flagged
                        ? AppColors.statusAttentionBg
                        : AppColors.surfaceDim,
                    borderRadius: BorderRadius.circular(AppSpacing.xs),
                  ),
                  child: Text(
                    mark,
                    style: textTheme.labelLarge?.copyWith(
                      color: flagged
                          ? AppColors.statusAttention
                          : AppColors.inkMuted,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
              ],
              Text(position,
                  style: textTheme.labelMedium
                      ?.copyWith(color: AppColors.inkMuted)),
            ],
          ),
          for (final (label, value, min, max, onChanged) in steppers) ...[
            const SizedBox(height: AppSpacing.m),
            CounterStepper(
              label: label,
              value: value,
              min: min,
              // The rule, enforced where it is broken rather than at Submit.
              max: max,
              onChanged: onChanged,
            ),
          ],
          for (final other in others) ...[
            const SizedBox(height: AppSpacing.s),
            other,
          ],
          if (issues case final String text) ...[
            const SizedBox(height: AppSpacing.m),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.s),
              decoration: BoxDecoration(
                color: AppColors.statusAttentionBg,
                borderRadius: BorderRadius.circular(AppSpacing.xs),
              ),
              child: Text(
                text,
                style: textTheme.bodyMedium
                    ?.copyWith(color: AppColors.statusAttention),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The page past the last card: swipe here, tap once, keep walking.
class _AddNextPage extends StatelessWidget {
  const _AddNextPage({
    required this.number,
    required this.label,
    required this.onAdd,
  });

  final int number;
  final String label;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.m),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // A ≥48 dp target that says which card it will be, so the tap is a
            // confirmation rather than a guess.
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add_home_rounded),
              label: Text('$label $number'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(56),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyTally extends StatelessWidget {
  const _EmptyTally({
    required this.label,
    required this.actionLabel,
    required this.onStart,
  });

  final String label;
  final String actionLabel;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: textTheme.titleMedium),
        const SizedBox(height: AppSpacing.m),
        FilledButton.icon(
          onPressed: onStart,
          icon: const Icon(Icons.add_home_rounded),
          label: Text(actionLabel),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(56),
          ),
        ),
      ],
    );
  }
}
