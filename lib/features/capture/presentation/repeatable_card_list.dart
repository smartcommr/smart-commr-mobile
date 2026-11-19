import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/step_badge.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import 'field_view.dart';
import 'form_session.dart';

/// The add-card pattern for `repeatable_group` (BUILD_PLAN 3.7, M-UI-004).
///
/// A list of cards, each titled by the group's `item_label_field`: tap to
/// edit in a full screen of its own, swipe to delete behind a confirm sheet,
/// and an empty state that says what to add rather than showing a bare zero.
/// Cards never hold a form inline — one concern per screen, and a card list
/// stays scannable while walking.
///
/// Appearances (contract §4): `card_list` is this. `preset_items` seeds one
/// locked row per option code (MON-02's 13 focus areas) — nothing to add or
/// delete, only to fill in. `step_per_item` renders as a card list here; its
/// one-item-per-wizard-step flow belongs to MOB-10 in Phase 7, as
/// `counter_sequence`'s swipe-advance household cards belong to REP-07 in
/// Phase 10 — both degrade to a card list, which captures the same payload.
class RepeatableCardList extends StatefulWidget {
  const RepeatableCardList({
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

  @override
  State<RepeatableCardList> createState() => _RepeatableCardListState();
}

class _RepeatableCardListState extends State<RepeatableCardList> {
  var _seeded = false;

  bool get _isPreset => widget.field.appearance == Appearance.presetItems;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final session = widget.session;
    final field = widget.field;

    if (_isPreset && !_seeded) {
      _seeded = true;
      session.seedPresetItems(widget.scope, field, hausa: hausa);
    }

    final items = session.itemsOf(widget.scope, field);
    final label = field.labelFor(hausa: hausa);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The header carries the count, and for a fixed grid the *progress*.
        //
        // The two lists mean different things by a number. A `card_list` grows
        // as the worker adds people, so the interesting figure is how many there
        // are now — MON-04's running count badge (M-MON04-010), which a
        // registration desk reads against the paper sheet as it goes. A
        // `preset_items` list is a fixed set of questions, so the interesting
        // figure is how many are answered — MON-02's progress ticks
        // (M-MON02-010), where "13" on its own tells a supervisor nothing.
        Row(
          children: [
            Expanded(child: FieldHeading(field: field, hausa: hausa)),
            _CountBadge(
              label: _isPreset
                  ? l10n.repeatableProgress(_answeredCount(items), items.length)
                  : l10n.repeatableCount(items.length),
            ),
          ],
        ),
        if (items.isEmpty)
          EmptyState(
            icon: Icons.add_box_outlined,
            message: l10n.repeatableEmpty,
          )
        else
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.s),
              child: _ItemCard(
                // 1-based, the card's place in the list — the same number the
                // section hub's badge shows for a section.
                index: i + 1,
                title: _titleOf(items[i], i, hausa: hausa, l10n: l10n),
                issues: _issueTextOf(items[i], i, hausa: hausa, l10n: l10n),
                advice: _adviceTextOf(items[i], l10n: l10n),
                // The per-card tick. Deliberately "answered **and** valid", so a
                // half-filled card cannot wear a tick — a tick that appears
                // before the card is actually done teaches a supervisor to stop
                // reading them.
                done: _isDone(items[i], i, hausa: hausa, l10n: l10n),
                deletable: !_isPreset,
                onTap: () => _openEditor(i),
                onDelete: () => _confirmDelete(i),
              ),
            ),
        if (!_isPreset) ...[
          const SizedBox(height: AppSpacing.xs),
          OutlinedButton.icon(
            onPressed: _addAndEdit,
            icon: const Icon(Icons.add_rounded),
            label: Text(l10n.repeatableAdd(label)),
          ),
        ],
      ],
    );
  }

  /// How many cards have actually been answered.
  int _answeredCount(List<Map<String, dynamic>> items) =>
      items.where(_hasAnyAnswer).length;

  /// Whether a card carries any answer at all.
  ///
  /// A `preset_items` list pre-creates every card, so "there are 13 cards" says
  /// nothing about whether anyone has been through them — the count has to look
  /// inside. `item_label_field` is excluded because a preset card arrives with it
  /// already filled (it *is* the question), so counting it would report all 13
  /// answered before the supervisor had touched one.
  bool _hasAnyAnswer(Map<String, dynamic> item) {
    final labelField = widget.field.itemLabelField;
    for (final child in widget.field.children) {
      if (child.property == labelField || child.id == labelField) continue;
      final value = item[child.property];
      if (value == null) continue;
      if (value is String && value.trim().isEmpty) continue;
      if (value is Iterable && value.isEmpty) continue;
      if (value is Map && value.isEmpty) continue;
      return true;
    }
    return false;
  }

  /// Answered *and* valid — the state a tick is allowed to claim.
  bool _isDone(
    Map<String, dynamic> item,
    int index, {
    required bool hausa,
    required AppLocalizations l10n,
  }) =>
      _hasAnyAnswer(item) &&
      _issueTextOf(item, index, hausa: hausa, l10n: l10n) == null;

  /// Cards read by their `item_label_field` answer — a code resolves to its
  /// label so a card says "Health facility", not `health_facilities`.
  String _titleOf(
    Map<String, dynamic> item,
    int index, {
    required bool hausa,
    required AppLocalizations l10n,
  }) {
    final labelField = widget.field.itemLabelField;
    final child = widget.field.children
        .where((c) => c.id == labelField || c.property == labelField)
        .firstOrNull;
    final value = labelField == null ? null : item[labelField];
    if (value is String && value.trim().isNotEmpty) {
      final isChoice = child?.widget == FieldWidget.selectOne ||
          child?.widget == FieldWidget.selectMulti;
      return isChoice
          ? widget.session.catalog.labelFor(value, hausa: hausa)
          : value;
    }
    return l10n.repeatableEntry(index + 1);
  }

  /// One line telling the worker this card still needs something.
  ///
  /// Covers **both** kinds of problem, and the second one is here because
  /// leaving it out is a mistake this project has now made three times: a rule
  /// the gate counts but no screen renders means Submit refuses with nothing on
  /// screen to explain it (Phase 7's Section H, Phase 8's MOB-02). A tool's own
  /// `blocks` rule on a child field lands on a *card*, so the card has to say so.
  String? _issueTextOf(
    Map<String, dynamic> item,
    int index, {
    required bool hausa,
    required AppLocalizations l10n,
  }) {
    if (!widget.session.showErrors) return null;
    final missing = <String>[];
    for (final child in widget.field.children) {
      final issues = widget.session.validator.issuesForField(child, item);
      if (issues.isNotEmpty) missing.add(child.labelFor(hausa: hausa));
    }
    // A tool rule states its own sentence, so it is shown as written rather than
    // folded into the "required:" list — it is not necessarily about absence.
    final blockers = <String>[];
    for (final child in widget.field.children) {
      for (final augmentation in widget.session.augmentations) {
        final blocker = augmentation.blocks(child, item, l10n);
        if (blocker != null) blockers.add(blocker);
      }
    }
    // The server's own refusal on this card, if it has been refused (10.8).
    final fromServer =
        widget.session.serverMessagesForItem(widget.field, index);
    if (missing.isEmpty && blockers.isEmpty && fromServer.isEmpty) return null;
    return [
      if (missing.isNotEmpty) '${l10n.validationRequired}: ${missing.join(', ')}',
      ...blockers,
      ...fromServer,
    ].join('\n');
  }

  /// A note about one card that does not stop Submit (see
  /// [CaptureAugmentation.advises]).
  ///
  /// Unlike [_issueTextOf] this is shown **whether or not Submit has been tried**:
  /// its whole purpose is to be seen while the work is still being done. A
  /// "revisit due" that only appeared after pressing Send would arrive on the one
  /// day it is useless.
  String? _adviceTextOf(
    Map<String, dynamic> item, {
    required AppLocalizations l10n,
  }) {
    final notes = <String>[];
    for (final augmentation in widget.session.augmentations) {
      final advice =
          augmentation.advises(widget.field, item, widget.session.payload, l10n);
      if (advice != null) notes.add(advice);
    }
    return notes.isEmpty ? null : notes.join('\n');
  }

  Future<void> _addAndEdit() async {
    final session = widget.session;
    session.addItem(widget.scope, widget.field, <String, dynamic>{});
    final index = session.itemsOf(widget.scope, widget.field).length - 1;
    await _openEditor(index);
  }

  /// Open card [index]; keep walking forward while the worker taps **Next**.
  ///
  /// A fixed grid (MON-02's 13 focus areas) is answered top to bottom, and
  /// returning to the list after every card made each of the 13 cost two taps
  /// and a scroll. The card's primary action is therefore *Next* until the last
  /// card, and the walk is driven from here rather than by the card replacing
  /// itself, so the blank-card clean-up below still runs for every card left.
  Future<void> _openEditor(int index) async {
    final session = widget.session;
    var current = index;
    while (true) {
      final items = session.itemsOf(widget.scope, widget.field);
      if (current < 0 || current >= items.length) break;

      final action = await Navigator.of(context).push<RepeatableItemAction>(
        MaterialPageRoute<RepeatableItemAction>(
          builder: (_) => RepeatableItemScreen(
            session: session,
            field: widget.field,
            item: items[current],
            index: current,
            hasNext: current + 1 < items.length,
          ),
        ),
      );

      session.touch();
      // A card the worker opened and left untouched is not an entry — leaving
      // a blank card behind would read as data that exists.
      final after = session.itemsOf(widget.scope, widget.field);
      var removed = false;
      if (current < after.length && _isBlankItem(after[current])) {
        session.removeItem(widget.scope, widget.field, current);
        removed = true;
      }
      if (action != RepeatableItemAction.next || !mounted) break;
      // The next card is at the same index once a blank one was dropped.
      current = removed ? current : current + 1;
    }
    if (mounted) setState(() {});
  }

  bool _isBlankItem(Map<String, dynamic> item) => item.values.every(
    (v) =>
        v == null ||
        (v is String && v.trim().isEmpty) ||
        (v is List && v.isEmpty) ||
        (v is Map && v.isEmpty),
  );

  Future<void> _confirmDelete(int index) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.repeatableDeleteTitle,
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: AppSpacing.s),
              Text(
                l10n.repeatableDeleteBody,
                style: Theme.of(sheetContext).textTheme.bodyLarge,
              ),
              const SizedBox(height: AppSpacing.l),
              FilledButton(
                onPressed: () => Navigator.of(sheetContext).pop(false),
                child: Text(l10n.actionCancel),
              ),
              const SizedBox(height: AppSpacing.s),
              OutlinedButton(
                onPressed: () => Navigator.of(sheetContext).pop(true),
                child: Text(l10n.actionDelete),
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed == true) {
      widget.session.removeItem(widget.scope, widget.field, index);
    }
    return;
  }
}

/// The count, or the progress, beside a repeatable's heading.
class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s, vertical: AppSpacing.xs),
        decoration: BoxDecoration(
          // A neutral surface, not a status colour: a count is not a sync state
          // and not an outcome (M-UI-005).
          color: AppColors.surfaceCard,
          borderRadius: BorderRadius.circular(AppSpacing.radiusField),
          border: Border.all(color: AppColors.outlineFaint),
        ),
        child: Text(
          label,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: AppColors.inkMuted),
        ),
      );
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({
    required this.index,
    required this.title,
    required this.issues,
    required this.advice,
    required this.deletable,
    required this.onTap,
    required this.onDelete,
    this.done = false,
  });

  /// 1-based position in the list, shown in the trailing [StepBadge].
  final int index;

  final String title;
  final String? issues;

  /// Guidance, not a blocker — amber, and it never suppresses the done tick,
  /// because a card can be complete and still owe a revisit.
  final String? advice;

  final bool done;
  final bool deletable;
  final VoidCallback onTap;
  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    final card = Material(
      color: AppColors.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        side: BorderSide(
          color: issues == null
              ? AppColors.outlineFaint
              : AppColors.statusAttention,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: Container(
          constraints: const BoxConstraints(minHeight: AppSpacing.touchMin),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.m,
            vertical: AppSpacing.s,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(title, style: textTheme.titleMedium),
                    if (advice case final String note)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.xs),
                        child: Row(
                          children: [
                            // An `advises` note is violet, not amber. BUILD_PLAN
                            // task 10.5 says amber, and that wording predates the
                            // advisory palette Phase 7 had to introduce: amber is
                            // `statusPending`, which means **waiting to send**, so
                            // "revisit due today" in amber reads as a sync state on
                            // a row that has not been sent (M-UI-005). `noticeAction`
                            // is the colour for "this wants your attention" that is
                            // not a sync state.
                            const Icon(Icons.schedule_rounded,
                                size: 16, color: AppColors.noticeAction),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                note,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelMedium
                                    ?.copyWith(color: AppColors.noticeAction),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (issues != null)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.xs),
                        child: FieldErrorText(message: issues!),
                      ),
                  ],
                ),
              ),
              // The number, not a chevron — the same trailing badge the
              // section hub and the supervision report use (M-SYS-041). A
              // chevron said only "this opens", which every card here does,
              // and it left this list the odd one out among the screens that
              // imitate the hub. The badge also carries the progress tick
              // (M-MON02-010) that used to sit on the left: number while the
              // card is unfinished, filled tick once it is done, which is a
              // change of *shape* rather than colour alone.
              Semantics(
                label: done
                    ? AppLocalizations.of(context).repeatableCardDone
                    : null,
                child: StepBadge(index: index, done: done),
              ),
            ],
          ),
        ),
      ),
    );

    if (!deletable) return card;

    return Dismissible(
      key: ValueKey('$title-${issues ?? ''}'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async {
        await onDelete();
        // The confirm sheet performs the delete itself, so the card is never
        // dismissed by the gesture alone — no orphaned animation state.
        return false;
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.m),
        decoration: BoxDecoration(
          color: AppColors.statusAttentionBg,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        ),
        child: const Icon(Icons.delete_outline_rounded,
            color: AppColors.statusAttention),
      ),
      child: card,
    );
  }
}

/// How the worker left a [RepeatableItemScreen].
enum RepeatableItemAction { done, next }

/// One repeatable entry, edited on its own screen. Answers autosave into the
/// item as they are given, so a kill mid-card resumes mid-card.
///
/// With a card after this one, the primary action is **Next** (validate, then
/// the list opens the following card) and **Done** steps down to the secondary
/// slot; on the last card Done is primary. Both validate the same way.
class RepeatableItemScreen extends StatelessWidget {
  const RepeatableItemScreen({
    super.key,
    required this.session,
    required this.field,
    required this.item,
    required this.index,
    this.hasNext = false,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> item;
  final int index;
  final bool hasNext;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';

    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: Text(field.labelFor(hausa: hausa)),
          ),
          body: SafeArea(
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.gutter),
              children: [
                Text(
                  l10n.repeatableEntry(index + 1),
                  style: Theme.of(context)
                      .textTheme
                      .labelMedium
                      ?.copyWith(color: AppColors.inkMuted),
                ),
                const SizedBox(height: AppSpacing.m),
                for (final child in field.children) ...[
                  FieldView(session: session, field: child, scope: item),
                  const SizedBox(height: AppSpacing.l),
                ],
              ],
            ),
          ),
          bottomNavigationBar: BottomActionBar(
            secondary: hasNext
                ? OutlinedButton.icon(
                    onPressed: () => _leave(context, RepeatableItemAction.done),
                    icon: const Icon(Icons.check_rounded),
                    label: Text(l10n.actionDone),
                  )
                : null,
            primary: BigPrimaryButton(
              label: hasNext ? l10n.actionNext : l10n.actionDone,
              icon: hasNext ? Icons.arrow_forward_rounded : Icons.check_rounded,
              onPressed: () => _leave(
                context,
                hasNext ? RepeatableItemAction.next : RepeatableItemAction.done,
              ),
            ),
          ),
        );
      },
    );
  }

  void _leave(BuildContext context, RepeatableItemAction action) {
    // Recomputed on tap: typing writes silently, so a list read at build time
    // would be one keystroke stale.
    final blocked = field.children.any(
        (child) => session.validator.issuesForField(child, item).isNotEmpty);
    if (blocked) {
      session.revealErrors();
      return;
    }
    Navigator.of(context).pop(action);
  }
}
