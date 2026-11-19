import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/pictogram.dart';
import '../../../core/widgets/step_badge.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../domain/form_schema_doc.dart';
import 'capture_augmentation.dart';
import 'field_view.dart';
import 'form_session.dart';
import 'pictogram_registry.dart';

/// The Section Hub (BUILD_PLAN 3.3, M-UI-003) — how `sectioned` tools open.
///
/// A list of sections with pictograms, a completion tick or an "n missing"
/// chip each, and a progress line: the worker sees at a glance what is left,
/// and can fill sections in whatever order the community conversation takes.
/// Sections open full-screen (rendering contract §2) and save on back, since
/// every answer is already in the draft (M-SYS-021).
class SectionHubScreen extends StatelessWidget {
  const SectionHubScreen({
    super.key,
    required this.session,
    required this.title,
    required this.onSubmit,
  });

  final FormSession session;
  final String title;
  final Future<void> Function() onSubmit;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';

    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final sections = session.doc.sections;
        final extras = [
          for (final augmentation in session.augmentations)
            ...augmentation.extraSections(session),
        ];
        final complete =
            sections.where((s) => session.isComplete(s, l10n)).length;

        return Scaffold(
          appBar: AppBar(title: Text(title)),
          body: SafeArea(
            child: Column(
              children: [
                _ProgressHeader(done: complete, total: sections.length),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.all(AppSpacing.gutter),
                    itemCount: sections.length + extras.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: AppSpacing.s),
                    itemBuilder: (context, i) {
                      // A tool's own sections follow the document's (Phase 27),
                      // optional and outside the progress count.
                      if (i >= sections.length) {
                        final extra = extras[i - sections.length];
                        return _ExtraSectionTile(
                          key: ValueKey('extra-section-${extra.key}'),
                          section: extra,
                          onTap: () async {
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute<void>(builder: extra.page),
                            );
                            session.touch();
                          },
                        );
                      }
                      final section = sections[i];
                      final missing = session.missingCount(section, l10n);
                      final started = session.isStarted(section, l10n);
                      // A section that is a list the worker ADDS to (households,
                      // sites, revisits, attendees) says how many it holds, so the
                      // hub reads as the day's running tally without opening each
                      // tile (phase 26). A `preset_items` list is excluded: its
                      // length is fixed by the option list, so the number would be
                      // the same on every device on every day — the same reasoning
                      // that gives MON-02 a progress badge and MON-04 a count.
                      final entries = [
                        for (final f in section.fields)
                          if (f.widget == FieldWidget.repeatableGroup &&
                              f.appearance != Appearance.presetItems)
                            session.itemsOf(session.payload, f).length,
                      ];
                      return _SectionTile(
                        // 1-based, and it is the section's place in the tool,
                        // not its place in this list — they are the same today
                        // because the hub shows every section.
                        index: i + 1,
                        // The first section that is not finished. The design
                        // marks it with a teal border, which is the only thing
                        // on this screen that answers "where was I".
                        isNext: sections
                                .take(i)
                                .every((s) => session.isComplete(s, l10n)) &&
                            !session.isComplete(section, l10n),
                        label: section.labelFor(hausa: hausa),
                        pictogram: section.pictogram,
                        // From the session, not `missing == 0`: a section that
                        // demands nothing has no missing answers before it has
                        // been opened, and the tile used to tick it while the
                        // header counted it — two claims about the same section,
                        // on the same screen, from two different rules.
                        done: session.isComplete(section, l10n),
                        missing: missing,
                        started: started,
                        subtitle: entries.isEmpty
                            ? null
                            : l10n.repeatableCount(
                                entries.fold(0, (a, b) => a + b)),
                        onTap: () => _openSection(context, session, sections, i),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: BottomActionBar(
            primary: BigPrimaryButton(
              label: l10n.actionSubmit,
              icon: Icons.send_rounded,
              onPressed: () async {
                if (!session.isSubmittable(l10n)) {
                  session.revealErrors();
                  return;
                }
                await onSubmit();
              },
            ),
          ),
        );
      },
    );
  }
}

/// Open section [index] full-screen and keep walking forward while the worker
/// taps **Next** — the same flow the wizard gives, without losing the hub.
///
/// The section's primary action is *Next* until the last section, so a tool
/// like MON-02 (visit → focus areas → closing) reads top to bottom without a
/// round trip through the hub between each; Back always returns here.
Future<void> _openSection(
  BuildContext context,
  FormSession session,
  List<SectionSpec> sections,
  int index,
) async {
  var current = index;
  while (current >= 0 && current < sections.length) {
    final action = await Navigator.of(context).push<SectionAction>(
      MaterialPageRoute<SectionAction>(
        builder: (_) => SectionEditorScreen(
          session: session,
          section: sections[current],
          hasNext: current + 1 < sections.length,
        ),
      ),
    );
    // Answers typed in the section arrived silently; the hub's ticks re-read
    // them on return.
    //
    // Deliberately NOT `session.sectionComplete(section)`. This runs on every
    // return including the ones that changed nothing, and a worker may reopen a
    // section as often as they like — so the hook would come to mean "was
    // looked at" rather than "is finished", and a seeding tool like MOB-10
    // would seed again each visit. `sectioned` mode not firing it is a
    // documented limit (see CaptureAugmentation.onSectionComplete) and a test
    // pins it; giving the hub a real completion edge is the fix, not calling it
    // from here.
    session.touch();
    if (action != SectionAction.next || !context.mounted) break;
    current += 1;
  }
}

/// How the worker left a [SectionEditorScreen].
enum SectionAction { done, next }

class _ProgressHeader extends StatelessWidget {
  const _ProgressHeader({required this.done, required this.total});

  final int done;
  final int total;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.gutter,
        AppSpacing.s,
        AppSpacing.gutter,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.hubProgress(done, total),
            style: Theme.of(context)
                .textTheme
                .labelMedium
                ?.copyWith(color: AppColors.inkMuted),
          ),
          const SizedBox(height: AppSpacing.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : done / total,
              minHeight: 6,
              backgroundColor: AppColors.outlineFaint,
              valueColor: AlwaysStoppedAnimation(scheme.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTile extends StatelessWidget {
  const _SectionTile({
    required this.index,
    required this.isNext,
    required this.label,
    required this.pictogram,
    required this.done,
    required this.missing,
    required this.started,
    required this.onTap,
    this.subtitle,
  });

  final int index;
  final bool isNext;
  final String label;
  final String? pictogram;
  final bool done;
  final int missing;
  final bool started;
  final VoidCallback onTap;

  /// "3 entries" for a list section, null otherwise.
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: AppColors.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        // The next unfinished section wears the accent border. It is how the
        // design answers "where was I" on a hub a worker leaves and returns to
        // all day — and it is a border rather than a fill, so it survives being
        // the only coloured thing on a screen of white rows.
        side: BorderSide(
          color: isNext ? AppColors.primary : AppColors.outlineFaint,
          width: isNext ? AppSpacing.strokeSelected : AppSpacing.strokeHairline,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.m),
          child: Row(
            children: [
              Pictogram(
                icon: pictogramGlyph(pictogram),
                size: PictogramSize.small,
              ),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: textTheme.titleMedium),
                    if (subtitle case final String text)
                      Text(text,
                          key: ValueKey('section-entries-$index'),
                          style: textTheme.bodySmall
                              ?.copyWith(color: AppColors.inkMuted)),
                    const SizedBox(height: AppSpacing.xs),
                    // Status reads through icon + text, never colour alone.
                    //
                    // `noticeSettled`, not the teal that means *sent* (M-UI-005).
                    // A finished section is finished on this handset — the record
                    // it belongs to is still a draft in the worker's hand, and
                    // this hub is the screen they spend the most time on, so a
                    // teal tick here was the app's loudest place to say "gone to
                    // the server" about something that had not left. Swept
                    // 2026-08-03 (Phase 12.4) at Salim's direction; it had been
                    // recorded as a known violation since Phase 10.
                    Row(
                      children: [
                        Icon(
                          done
                              ? Icons.check_circle_rounded
                              : started
                                  ? Icons.edit_rounded
                                  : Icons.radio_button_unchecked_rounded,
                          size: 18,
                          color: done
                              ? AppColors.noticeSettled
                              : AppColors.inkMuted,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Text(
                          done
                              ? l10n.hubStatusComplete
                              : started
                                  ? l10n.hubStatusMissing(missing)
                                  : l10n.hubStatusNotStarted,
                          style: textTheme.bodyMedium?.copyWith(
                            color: done
                                ? AppColors.noticeSettled
                                : AppColors.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              // The design's trailing badge: the section **number** while it is
              // unfinished, a filled tick once it is done. Not a chevron — the
              // number tells a worker how many sections there are and which one
              // they are looking at, and the number→tick swap is a change of
              // shape, so completion survives colour-blindness and glare
              // (M-SYS-041). The chevron said only "this opens", which every
              // row on the screen does.
              StepBadge(index: index, done: done),
            ],
          ),
        ),
      ),
    );
  }
}

/// One section, full-screen. Answers autosave, so leaving by Back keeps
/// everything — the Done/Next button is reassurance, not a save. With a
/// section after this one the primary action is **Next** (the hub then opens
/// it); on the last section it is **Done**, back to the hub.
class SectionEditorScreen extends StatelessWidget {
  const SectionEditorScreen({
    super.key,
    required this.session,
    required this.section,
    this.hasNext = false,
  });

  final FormSession session;
  final SectionSpec section;
  final bool hasNext;

  /// Whether this section is a single full-screen workspace rather than a list
  /// of fields to scroll through.
  ///
  /// Only a lone `counter_sequence` qualifies, and the "lone" matters: a section
  /// that put a tally beside other fields would still need the list, and giving
  /// the tally the whole screen would bury them.
  bool get _fillsTheScreen =>
      section.fields.length == 1 &&
      section.fields.single.appearance == Appearance.counterSequence;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hausa = Localizations.localeOf(context).languageCode == 'ha';

    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: Text(section.labelFor(hausa: hausa))),
        // A `counter_sequence` section is a **workspace, not a form page**: one
        // card at a time, filling whatever is left between the app bar and the
        // Next button, with its own scroll inside. So it is laid out in a Column
        // with bounded height rather than inside a ListView.
        //
        // Inside a ListView it could only ever guess how much room it had — the
        // list is vertically unbounded, so nothing can measure the space that
        // remains — and the guess counted the chrome as usable. On a handset that
        // put the bottom of the card underneath the Next bar, where it could not
        // be reached: REP-07's House-to-house section scrolled once and then
        // stopped with a stepper still off screen. Bounded height removes the
        // guess instead of improving it.
        body: SafeArea(
          child: _fillsTheScreen
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.gutter),
                  child: FieldView(
                    session: session,
                    field: section.fields.single,
                    scope: session.payload,
                    sectionId: section.id,
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.gutter),
                  children: [
                    for (final field in section.fields) ...[
                      FieldView(
                        session: session,
                        field: field,
                        scope: session.payload,
                        sectionId: section.id,
                      ),
                      const SizedBox(height: AppSpacing.l),
                    ],
                  ],
                ),
        ),
        bottomNavigationBar: BottomActionBar(
          primary: BigPrimaryButton(
            label: hasNext ? l10n.actionNext : l10n.actionDone,
            icon: hasNext ? Icons.arrow_forward_rounded : Icons.check_rounded,
            onPressed: () {
              final missing = session.missingCount(section, l10n);
              if (missing > 0) {
                session.revealErrors();
                return;
              }
              Navigator.of(context)
                  .pop(hasNext ? SectionAction.next : SectionAction.done);
            },
          ),
        ),
      ),
    );
  }
}


/// A section a tool added (see [CaptureAugmentation.extraSections]) — the same card as a
/// document section, but optional: no completion state and no step number, because
/// it is never part of what makes a record submittable.
class _ExtraSectionTile extends StatefulWidget {
  const _ExtraSectionTile({super.key, required this.section, required this.onTap});

  final AugmentedSection section;
  final Future<void> Function() onTap;

  @override
  State<_ExtraSectionTile> createState() => _ExtraSectionTileState();
}

class _ExtraSectionTileState extends State<_ExtraSectionTile> {
  Future<String?>? _subtitle;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _subtitle = widget.section.subtitle?.call(AppLocalizations.of(context));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: AppColors.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        side: const BorderSide(color: AppColors.outlineFaint, width: AppSpacing.strokeHairline),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        onTap: () async {
          await widget.onTap();
          if (!mounted) return;
          // What the page changed (pictures added or removed) is in the database,
          // not the session, so the count is re-read on return.
          setState(() => _subtitle = widget.section.subtitle?.call(l10n));
        },
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.m),
          child: Row(
            children: [
              Pictogram(icon: widget.section.icon, size: PictogramSize.small),
              const SizedBox(width: AppSpacing.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.section.label(l10n), style: textTheme.titleMedium),
                    FutureBuilder<String?>(
                      future: _subtitle,
                      builder: (context, snapshot) => Text(
                        snapshot.data ?? l10n.hubSectionOptional,
                        style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: AppColors.inkMuted),
            ],
          ),
        ),
      ),
    );
  }
}
