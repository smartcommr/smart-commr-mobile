import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../../core/constants/submission_state.dart';
import '../../../core/constants/tools.dart';
import '../../../core/data/geo_repository.dart';
import '../../../core/data/project_repository.dart';
import '../../../core/db/app_database.dart';
import '../../../core/services/location_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/sync_status_chip.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../capture/data/draft_repository.dart';
import '../../capture/data/option_catalog.dart';
import '../../capture/data/reference_repository.dart';
import '../../capture/domain/form_schema_doc.dart';
import '../../capture/presentation/form_session.dart';
import '../../capture/presentation/review_summary.dart';

/// A record this device sent, read-only (mobile Phase 28).
///
/// The answers are laid out with the wizard's own review step, minus its Edit
/// buttons, against **the schema version the record was captured under** — not
/// the latest. A form revised since would otherwise relabel, reorder or drop
/// answers the worker actually gave. Old versions stay in `form_schemas`
/// (the pull never deletes one), so the exact one is normally there.
class SentRecordScreen extends StatefulWidget {
  const SentRecordScreen({super.key, required this.submissionId});

  final String submissionId;

  @override
  State<SentRecordScreen> createState() => _SentRecordScreenState();
}

class _SentRecordScreenState extends State<SentRecordScreen> {
  final _db = GetIt.instance<AppDatabase>();

  Submission? _submission;
  FormSession? _session;
  String? _communityName;
  var _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final row = await (_db.select(_db.submissions)
          ..where((t) => t.id.equals(widget.submissionId))
          ..limit(1))
        .getSingleOrNull();
    FormSession? session;
    String? communityName;
    if (row != null) {
      final schema = await (_db.select(_db.formSchemas)
            ..where((t) =>
                t.code.equals(row.toolCode) & t.version.equals(row.formVersion))
            ..orderBy([(t) => OrderingTerm.desc(t.version)])
            ..limit(1))
          .getSingleOrNull();
      final references = ReferenceRepository(
        _db,
        GetIt.instance<GeoRepository>(),
        GetIt.instance<ProjectRepository>(),
      );
      if (schema != null) {
        try {
          final doc = FormSchemaDoc.parse(
            jsonDecode(schema.schemaJson) as Map<String, dynamic>,
          );
          if (!doc.isSystem && doc.sections.isNotEmpty) {
            final catalog = OptionCatalog(_db);
            await catalog.warmUp();
            session = FormSession(
              doc: doc,
              draftId: row.id,
              payload: Map<String, dynamic>.from(
                  jsonDecode(row.payloadJson) as Map? ?? const {}),
              drafts: GetIt.instance<DraftRepository>(),
              catalog: catalog,
              references: references,
              locations: GetIt.instance<LocationService>(),
              projectId: row.projectId,
              toolCode: row.toolCode,
            );
            await session.resolveReferenceNames();
          }
        } on UnsupportedRenderContract {
          session = null;
        }
      }
      final community = row.communityId;
      if (community != null) {
        communityName = await references.nameFor('community', community);
      }
    }
    if (!mounted) return;
    setState(() {
      _submission = row;
      _session = session;
      _communityName = communityName;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final row = _submission;
    if (row == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.sentRecordTitle)),
        body: EmptyState(
          icon: Icons.inventory_2_outlined,
          message: l10n.sentRecordMissing,
        ),
      );
    }
    final textTheme = Theme.of(context).textTheme;
    final tool = toolBySchemaCode(row.toolCode);
    final state = SubmissionState.fromName(row.state);
    final note = row.attentionReason;

    return Scaffold(
      appBar: AppBar(title: Text(tool?.label(l10n) ?? row.toolCode)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.myWorkSavedOn(_formatDate(row.capturedAt)),
                  style:
                      textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
                ),
              ),
              SyncStatusChip(state: state),
            ],
          ),
          if (_communityName != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(_communityName!, style: textTheme.titleMedium),
          ],
          if (note != null && note.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.m),
            Text(l10n.sentRecordReviewNote, style: textTheme.titleSmall),
            const SizedBox(height: AppSpacing.xs),
            Text(note, style: textTheme.bodyMedium),
          ],
          const SizedBox(height: AppSpacing.l),
          if (_session != null)
            ReviewSummary(session: _session!)
          else
            Text(
              l10n.sentRecordNoSchema,
              style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
            ),
        ],
      ),
    );
  }

  /// `yyyy-mm-dd`, as My Work prints it.
  static String _formatDate(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    final local = at.toLocal();
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }
}
