import 'dart:convert';

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';

import '../../../app/project_context_cubit.dart';
import '../../../core/constants/tools.dart';
import '../../../core/data/geo_repository.dart';
import '../../../core/data/project_repository.dart';
import '../../../core/data/weight_set_repository.dart';
import '../../../core/db/app_database.dart';
import '../../../core/services/location_service.dart';
import '../../../core/services/scoring_service.dart';
import '../../../core/sync/sync_engine.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/wizard_shell.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../communities/data/community_materializer.dart';
import '../data/draft_repository.dart';
import '../data/option_catalog.dart';
import '../data/reference_repository.dart';
import '../domain/form_schema_doc.dart';
import '../placeholder_tool_screen.dart';
import 'capture_augmentation.dart';
import 'computed_rule.dart';
import 'field_view.dart';
import 'form_session.dart';
import 'pre_submit_check.dart';
import 'review_summary.dart';
import 'section_hub_screen.dart';

/// Schema-driven capture. The tool's published document decides everything:
/// which fields exist, in what order, with what widgets, and which of the
/// three shells carries them (rendering contract §2) —
///
/// * `wizard` → [WizardShell] steps, one section per step, ending in a
///   review step with jump-edit (MOB-02's nine steps),
/// * `sectioned` → [SectionHubScreen], sections opened full-screen in any
///   order (MOB-04, MOB-09),
/// * `form` → a single screen (MOB-05, MOB-07),
/// * `system` → never rendered; machine-composed records.
///
/// A new tool is a published document, not a code change (P-ADR-004).
class FormRendererScreen extends StatefulWidget {
  const FormRendererScreen({
    super.key,
    required this.tool,
    this.communityId,
    this.draftId,
  });

  final ToolDef tool;

  /// Resume this exact draft instead of the tool's most recent one — set when
  /// a record is reopened for correction (M-MOB05-040).
  final String? draftId;

  /// The community this capture was started from (community detail → a tool
  /// shortcut). Seeds the document's `community` answer when it is still
  /// blank, so a worker standing in a community never picks it from a list
  /// they just came out of.
  final String? communityId;

  @override
  State<FormRendererScreen> createState() => _FormRendererScreenState();
}

enum _LoadState { loading, ready, noSchema, unsupported, needsProject }

class _FormRendererScreenState extends State<FormRendererScreen> {
  final _db = GetIt.instance<AppDatabase>();
  final _drafts = GetIt.instance<DraftRepository>();
  final _geo = GetIt.instance<GeoRepository>();

  FormSession? _session;
  String? _toolCode;
  var _state = _LoadState.loading;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final code = widget.tool.schemaCode;
    final row = code == null
        ? null
        : await (_db.select(_db.formSchemas)
              ..where((t) => t.code.equals(code))
              ..orderBy([(t) => OrderingTerm.desc(t.version)])
              ..limit(1))
            .getSingleOrNull();
    if (row == null) {
      if (mounted) setState(() => _state = _LoadState.noSchema);
      return;
    }

    final FormSchemaDoc doc;
    try {
      doc = FormSchemaDoc.parse(
        jsonDecode(row.schemaJson) as Map<String, dynamic>,
      );
    } on UnsupportedRenderContract {
      // Contract §2: refuse rather than guess a layout for a document this
      // build does not understand.
      if (mounted) setState(() => _state = _LoadState.unsupported);
      return;
    }
    if (doc.isSystem || doc.sections.isEmpty) {
      if (mounted) setState(() => _state = _LoadState.unsupported);
      return;
    }

    final catalog = OptionCatalog(_db);
    await catalog.warmUp();

    // The repository, not the cubit's cached state.
    //
    // The cubit is a UI cache that fills in asynchronously at app start, so
    // reading it here is a race between its first emit and this screen's own
    // async load — one that got tighter the moment `setActive` grew a
    // validating query, and lost outright in a widget test that opens a tool
    // immediately after boot. Losing it means the gate below refuses a capture
    // on a device that has a project selected, which is the most alarming
    // possible false positive: the worker is told to choose a project while the
    // chip above them displays one.
    //
    // The stored choice is the fact; the cubit is a view of it.
    final projectId = (await GetIt.instance<ProjectRepository>()
            .activeProject())
        ?.id;

    // MOB-04 with no project selected used to capture happily and then vanish:
    // the communities mirror is keyed on a project (NOT NULL), so the promotion
    // at submit dropped the row, leaving the worker with no community in the
    // list and none in any picker — with nothing on screen to say so. Refusing
    // at the door is the honest version of that, and it is the only place the
    // worker can still do something about it.
    //
    // Widened from MOB-04 alone to every [ToolDef.projectScoped] tool, which
    // was the product decision this comment used to defer. Project assignment
    // is what forced it: a submission is stamped with whatever project was
    // active when its draft was made, that can be none, and a record carrying
    // no project is one the server accepts and files under nothing — which is
    // worse than MOB-04's original failure, because at least a dropped
    // community is visibly absent.
    //
    // Two tools are deliberately not gated. REP-06 and REP-07 anchor to an
    // approved DIP day rather than a project and carry [ToolDef.dipGated]
    // instead; gating them here would hide a tally a worker is entitled to
    // file on a device whose chip happens to be empty.
    final tool = toolBySchemaCode(row.code);
    if ((tool?.projectScoped ?? row.code == CommunityMaterializer.toolCode) &&
        (projectId == null || projectId.isEmpty)) {
      if (mounted) setState(() => _state = _LoadState.needsProject);
      return;
    }

    _toolCode = row.code;
    final draft = await _drafts.resumeOrCreate(
      toolCode: row.code,
      formVersion: row.version,
      projectId: projectId,
      draftId: widget.draftId,
    );

    final references =
        ReferenceRepository(_db, _geo, GetIt.instance<ProjectRepository>());
    final payload = _drafts.decodePayload(draft);

    // A document with no `computed` field needs neither of these, and asking
    // for a weight-set the tool will not use is a query per capture for
    // nothing.
    final computedRules = doc.hasComputedFields
        ? GetIt.instance<ComputedRules>().all
        : const <ComputedRule>[];
    // A resumed assessment keeps the weight-set it was already scored under,
    // so reopening a draft after a reference pull does not silently re-score
    // what the worker confirmed last week (M-MOB09-020).
    final weightSet = computedRules.isEmpty
        ? WeightSet.v1
        : await GetIt.instance<WeightSetRepository>()
            .byVersion(payload['weightset_version'] as int?);

    final session = FormSession(
      doc: doc,
      draftId: draft.id,
      payload: payload,
      drafts: _drafts,
      catalog: catalog,
      references: references,
      locations: GetIt.instance<LocationService>(),
      // The **draft's** project, not the one on the chip. A submission is
      // stamped when its draft is made and `DraftRepository._adoptProject`
      // deliberately refuses to re-stamp it, so resuming after a project switch
      // hands back a draft belonging to the previous project. Scoping the
      // pickers to the active project instead let the two disagree: the worker
      // was offered the *new* project's communities and the record filed under
      // the *old* one, which is a cross-project record the server accepts —
      // wrong in every consumer that reads `project_id`, including the review
      // queue that decides who is even allowed to see it.
      //
      // Following the draft closes that by construction: whatever the record
      // will be stamped with is what the worker is answering in. The fallback
      // is for the pre-project case `_adoptProject` exists to fix — a
      // project-less draft has just been stamped with `projectId`, and a tool
      // that is not project-scoped may legitimately have neither.
      projectId: draft.projectId ?? projectId,
      toolCode: row.code,
      // A record the server refused, reopened for correction: its field errors go
      // back onto the fields they named (10.8, §7.4).
      serverErrors: _serverErrorsOf(draft.attentionDetailJson),
      augmentations:
          GetIt.instance<CaptureAugmentations>().forTool(row.code),
      computedRules: computedRules,
      weightSet: weightSet,
    );
    // Resume exactly: reference and geo answers come back as names, not codes.
    await session.resolveReferenceNames();
    await session.restoreGeoSelections(_geo);
    await _seedCommunity(session, references);
    for (final augmentation in session.augmentations) {
      await augmentation.prefill(session);
    }

    if (!mounted) return;
    setState(() {
      _session = session;
      _state = _LoadState.ready;
    });
  }

  /// Fills the `community` answer from the screen this capture was opened
  /// from, if the document asks for one and the worker has not answered it.
  ///
  /// Never overwrites: a half-finished draft for another community must keep
  /// its own answer, or opening the tool from the wrong tile would silently
  /// re-file a record already half written.
  Future<void> _seedCommunity(
    FormSession session,
    ReferenceRepository references,
  ) async {
    final id = widget.communityId;
    if (id == null || id.isEmpty) return;

    final field = session.doc.fields
        .where((f) =>
            f.widget == FieldWidget.reference &&
            f.options?.entity == 'community')
        .firstOrNull;
    if (field == null) return;
    if (session.payload[field.property] != null) return;

    final name = await references.nameFor('community', id);
    if (name != null) session.rememberReferenceName(id, name);
    session.write(session.payload, field, id);
  }

  @override
  void dispose() {
    _session?.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final session = _session;
    if (session == null) return;
    final l10n = AppLocalizations.of(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);

    // Tool-specific warnings (MOB-04's duplicate guard) get their say before
    // anything is queued; only the worker decides to stop.
    // Keyed on the schema code (`mob04_community`), which is what the
    // materializers and checks register against — not the document's display
    // tool code (`MOB-04`).
    final outcome = await GetIt.instance<PreSubmitChecks>()
        .run(context, _toolCode ?? '', session);
    if (outcome.abort) return;

    await session.submit(context: outcome.context);
    messenger.showSnackBar(SnackBar(content: Text(l10n.captureQueued)));
    navigator.pop();

    // Submit is one of the four foreground sync triggers (BUILD_PLAN 5.4).
    // Fire-and-forget on purpose: the capture is already durable, so nothing
    // about this worker's next action depends on whether a network exists.
    // The snackbar says "queued", not "sent", for exactly that reason.
    GetIt.instance<SyncEngine>().syncNow().ignore();
  }

  /// The server's `errors[]` as a path → message map.
  ///
  /// Only entries carrying **both** a path and a message are kept: an error with
  /// no path cannot be put on a field, and one with no message would render as an
  /// empty complaint. Those still reach the worker — My Work lists the whole array
  /// — so nothing is lost by declining to place them.
  static Map<String, String> _serverErrorsOf(String? json) {
    if (json == null || json.isEmpty) return const {};
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return const {};
      return {
        for (final entry in decoded)
          if (entry is Map)
            if ((entry['path'] as String?)?.isNotEmpty ?? false)
              if ((entry['message'] as String?)?.isNotEmpty ?? false)
                entry['path'] as String: entry['message'] as String,
      };
    } on Object {
      // A malformed detail blob must not stop a worker reopening their record.
      return const {};
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    switch (_state) {
      case _LoadState.loading:
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      case _LoadState.noSchema:
        return PlaceholderToolScreen(routeCode: widget.tool.routeCode);
      case _LoadState.unsupported:
        return Scaffold(
          appBar: AppBar(title: Text(widget.tool.label(l10n))),
          body: SafeArea(
            child: EmptyState(
              icon: Icons.system_update_rounded,
              title: l10n.unsupportedFormTitle,
              message: l10n.unsupportedFormBody,
            ),
          ),
        );
      case _LoadState.needsProject:
        return Scaffold(
          appBar: AppBar(title: Text(widget.tool.label(l10n))),
          body: SafeArea(
            child: EmptyState(
              icon: Icons.folder_off_rounded,
              title: l10n.projectNone,
              // Two different problems wear the same empty chip. "Pick a
              // project" is good advice only when there is one to pick; a
              // worker assigned to nothing would read it as an instruction
              // they are failing to follow, and go looking for a switcher that
              // has nothing in it.
              message: context
                      .watch<ProjectContextCubit>()
                      .state
                      .available
                      .isEmpty
                  ? l10n.captureNeedsProjectNoneAssigned
                  : l10n.captureNeedsProjectBody,
            ),
          ),
        );
      case _LoadState.ready:
        break;
    }

    final session = _session!;
    final title = widget.tool.label(l10n);

    return switch (session.doc.mode) {
      RenderMode.wizard => _WizardForm(
        session: session,
        title: title,
        onSubmit: _submit,
      ),
      RenderMode.sectioned => SectionHubScreen(
        session: session,
        title: title,
        onSubmit: _submit,
      ),
      // `form` mode (and any document that reaches here with one screen's
      // worth of fields): a single scroll with a bottom-docked Send.
      _ => _FlatForm(session: session, title: title, onSubmit: _submit),
    };
  }
}

/// `wizard` mode: one step per section, then review — except where a section
/// declares a `step_per_item` repeatable, which becomes one step per item
/// followed by a step that reviews them as a set (contract §4; MOB-10's
/// "one need per screen", M-MOB10-010).
class _WizardForm extends StatefulWidget {
  const _WizardForm({
    required this.session,
    required this.title,
    required this.onSubmit,
  });

  final FormSession session;
  final String title;
  final Future<void> Function() onSubmit;

  @override
  State<_WizardForm> createState() => _WizardFormState();
}

class _WizardFormState extends State<_WizardForm> {
  /// Bumped to re-enter [WizardShell] at another step when the review step
  /// jumps back to a section.
  var _shellKey = 0;
  var _initialStep = 0;

  void _jumpToStep(int step) => setState(() {
        _initialStep = step;
        _shellKey++;
      });

  @override
  Widget build(BuildContext context) {
    final session = widget.session;

    // The step list itself depends on the answers — a `step_per_item` section
    // gains and loses steps as needs are added and removed — so the plan is
    // rebuilt with the session, not once.
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final l10n = AppLocalizations.of(context);
        final hausa = Localizations.localeOf(context).languageCode == 'ha';
        final sections = session.doc.sections;

        final steps = <WizardStep>[];
        // Section index → its first step, so the review step's jump-edit still
        // lands on the right screen once a section spans several.
        final sectionStart = <int>[];

        for (final section in sections) {
          sectionStart.add(steps.length);
          final perItem = _perItemField(section);

          if (perItem == null) {
            steps.add(_sectionStep(session, section, l10n, hausa: hausa));
            continue;
          }

          final items = session.itemsOf(session.payload, perItem);
          for (var i = 0; i < items.length; i++) {
            steps.add(_itemStep(session, section, perItem, i, l10n,
                hausa: hausa));
          }
          // Always present, even with no items: it is where the worker adds
          // the first one, and where the set is reviewed once there are several
          // (MOB-10's ranked result hangs off this field via `below`). It is
          // the ordinary section step — the whole section rendered once — which
          // is also what makes it the step that reports the section finished.
          steps.add(_sectionStep(session, section, l10n, hausa: hausa));
        }

        steps.add(WizardStep(
          title: l10n.reviewTitle,
          validate: () {
            final issues = session.issues(l10n);
            if (issues.isEmpty) return null;
            session.revealErrors();
            return l10n.captureMissingCount(issues.length);
          },
          builder: (_) => ReviewSummary(
            session: session,
            onJumpToStep: (index) => _jumpToStep(
              index < sectionStart.length ? sectionStart[index] : 0,
            ),
          ),
        ));

        return WizardShell(
          key: ValueKey(_shellKey),
          title: widget.title,
          initialStep: _initialStep,
          submitLabel: l10n.actionSubmit,
          onSubmit: widget.onSubmit,
          steps: steps,
        );
      },
    );
  }

  /// An ordinary section: every field on one step.
  WizardStep _sectionStep(
    FormSession session,
    SectionSpec section,
    AppLocalizations l10n, {
    required bool hausa,
  }) =>
      WizardStep(
        title: section.labelFor(hausa: hausa),
        validate: () {
          final missing = session.missingCount(section, l10n);
          if (missing > 0) {
            session.revealErrors();
            return l10n.captureMissingCount(missing);
          }
          // The section is finished and the worker is leaving it — the moment a
          // tool may act on its answers (MOB-10 seeds one need per priority of
          // the assessment just picked).
          session.sectionComplete(section);
          return null;
        },
        // WizardShell scrolls the step itself — a plain column here.
        builder: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
      );

  /// One item of a `step_per_item` repeatable: its children, and nothing else,
  /// so the step asks about one need and not about the list.
  WizardStep _itemStep(
    FormSession session,
    SectionSpec section,
    FieldSpec repeatable,
    int index,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    final items = session.itemsOf(session.payload, repeatable);
    final item = index < items.length ? items[index] : <String, dynamic>{};
    final labelField = repeatable.itemLabelField;
    final label = labelField == null ? null : item[labelField];

    return WizardStep(
      // The need's own text names its step where there is one — a worker
      // stepping back through five screens needs to recognise which is which,
      // and "Need 3 of 5" alone does not tell them.
      title: label is String && label.trim().isNotEmpty
          ? label.trim()
          : l10n.wizardItemTitle(
              repeatable.labelFor(hausa: hausa),
              index + 1,
            ),
      validate: () {
        final missing = [
          for (final child in repeatable.children)
            ...session.validator.issuesForField(child, item,
                sectionId: section.id),
        ].length;
        if (missing == 0) return null;
        session.revealErrors();
        return l10n.captureMissingCount(missing);
      },
      builder: (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final child in repeatable.children) ...[
            FieldView(
              session: session,
              field: child,
              scope: item,
              sectionId: section.id,
            ),
            const SizedBox(height: AppSpacing.l),
          ],
          // Removing from the step that shows the item, rather than only from
          // the list screen: a worker who seeded five needs from an assessment
          // and finds one irrelevant should not have to walk to the end to drop
          // it.
          if (items.length > 1)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () {
                  session.removeItem(session.payload, repeatable, index);
                  // The step list just shrank; re-enter at this position, which
                  // now holds the following item (or the review of the set).
                  _jumpToStep(_stepOf(session, section, index));
                },
                icon: const Icon(Icons.delete_outline_rounded),
                label: Text(l10n.wizardItemRemove),
              ),
            ),
        ],
      ),
    );
  }

  /// Where an item's step sits in the flattened plan — recomputed rather than
  /// remembered, because the plan changes whenever the items do.
  int _stepOf(FormSession session, SectionSpec section, int index) {
    var step = 0;
    for (final candidate in session.doc.sections) {
      if (candidate.id == section.id) return step + index;
      final perItem = _perItemField(candidate);
      step += perItem == null
          ? 1
          : session.itemsOf(session.payload, perItem).length + 1;
    }
    return step;
  }

  /// The `step_per_item` repeatable a section expands over, if it has one.
  static FieldSpec? _perItemField(SectionSpec section) => section.fields
      .where((f) => f.isRepeatable && f.appearance == Appearance.stepPerItem)
      .firstOrNull;

}

/// `form` mode: every field on one screen.
class _FlatForm extends StatelessWidget {
  const _FlatForm({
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

    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final issues = session.issues(l10n);
        final fields = session.doc.fields;

        return Scaffold(
          appBar: AppBar(title: Text(title)),
          body: SafeArea(
            child: Column(
              children: [
                if (session.showErrors && issues.isNotEmpty)
                  Container(
                    width: double.infinity,
                    color: AppColors.statusAttentionBg,
                    padding: const EdgeInsets.all(AppSpacing.m),
                    child: Text(
                      l10n.captureMissingCount(issues.length),
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(color: AppColors.statusAttention),
                    ),
                  ),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.all(AppSpacing.gutter),
                    itemCount: fields.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: AppSpacing.l),
                    itemBuilder: (context, i) => FieldView(
                      session: session,
                      field: fields[i],
                      scope: session.payload,
                      sectionId: session.doc.sections.first.id,
                    ),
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
