import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:get_it/get_it.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/db/app_database.dart';
import '../../../core/media/attendance_sheet_queue.dart';
import '../../../core/media/media_budget.dart';
import '../../../core/sync/sync_cubit.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../l10n/gen/app_localizations.dart';
import 'sheet_review_screen.dart';

/// MON-04's paper path (M-MON04-030, FR-M-042): photograph the sheet people
/// actually signed, and hand it to a reviewer.
///
/// **Mobile's role ends here.** Transcription happens on a screen big enough to
/// do it honestly, which a venue and a 5-inch phone are not. So this screen
/// takes photographs, holds them encrypted, and reports where each one has got
/// to — it never asks the worker to type a single attendee off the page.
///
/// **A sheet is a bundle of pages** (phase 41). The real form this was measured
/// against — `1.1.9 Dambam WDC Deployment` — is 160 payees over sixteen continuation
/// sheets of one activity, so the screen photographs *pages* into one sheet and hands
/// the sheet in as one record. The order the worker confirms is the order the server
/// numbers them by: the paper's own handwritten corner numbers do not survive
/// scanning (that bundle's sixteenth page is written "9"), so they are not read.
class SheetCaptureScreen extends StatefulWidget {
  const SheetCaptureScreen({
    super.key,
    required this.activityTitle,
    this.communityId,
    this.projectId,
    this.activityLocation,
    this.activitySource,
    this.activityRowId,
    this.parkPath = kParkAttendanceSheet,
    this.titleOverride,
    this.explainerOverride,
    this.emptyBodyOverride,
  });

  /// The session header step 4 must send. `activityTitle` is the server's one
  /// required field, and it comes from the form the worker is already filling —
  /// the sheet's own printed header is deliberately not trusted.
  final String activityTitle;
  final String? communityId;
  final String? projectId;
  final String? activityLocation;

  /// MON-04 v2's activity anchor, forwarded to the park endpoint so a digitized
  /// sheet anchors exactly like a typed one (W-MON-04-040).
  final String? activitySource;
  final String? activityRowId;

  /// Which paper this is — the endpoint the photograph is handed to. MON-04's
  /// attendance sheet by default; REP-03 passes [kParkPaymentSheet] (§7.14).
  ///
  /// One screen for both because the *capture* is identical: hold the page up,
  /// photograph it, check it, hand it in. Only the destination and the words differ,
  /// and duplicating a screen over two strings would mean fixing the next camera bug
  /// twice.
  final String parkPath;
  final String Function(AppLocalizations)? titleOverride;
  final String Function(AppLocalizations)? explainerOverride;

  /// The empty state's body — the first words a worker reads on this screen, and the
  /// ones that were wrong for a payment sheet until a test noticed: the attendance
  /// copy promises "a reviewer will type it in", and for a payment sheet that
  /// reviewer is specifically finance.
  final String Function(AppLocalizations)? emptyBodyOverride;

  @override
  State<SheetCaptureScreen> createState() => _SheetCaptureScreenState();
}

class _SheetCaptureScreenState extends State<SheetCaptureScreen> {
  late final AttendanceSheetQueue _sheets =
      GetIt.instance<AttendanceSheetQueue>();
  late final MediaBudget _budget = GetIt.instance<MediaBudget>();
  final ImagePicker _picker = ImagePicker();

  List<MediaIndexEntry> _held = const [];

  /// The sheet being photographed. Every page taken while this is set joins the same
  /// bundle; "start a new sheet" clears it, which is the only way two sheets
  /// photographed one after the other stay two sheets.
  String? _bundleId;

  /// Which held rows still have their bytes. A pruned row is a row whose file is
  /// gone (M-DATA-005) — there is no stored flag to read, so the screen asks the
  /// filesystem once per load rather than implying a size that is no longer used.
  Set<String> _onDisk = const {};
  MediaUsage? _usage;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final held = await _sheets.allSheets();
    final present = <String>{};
    for (final row in held) {
      if (await File(row.path).exists()) present.add(row.sha256);
    }
    final usage = await _budget.usage();
    if (!mounted) return;
    setState(() {
      _held = held;
      _onDisk = present;
      _usage = usage;
    });
  }

  /// Held pages grouped into the sheets they belong to, newest sheet last.
  ///
  /// Grouped for display rather than stored that way: the rows are the truth and the
  /// bundle key is on them, so there is nothing to keep in step.
  List<_Bundle> get _bundles {
    final byId = <String, List<MediaIndexEntry>>{};
    for (final row in _held) {
      byId.putIfAbsent(bundleIdOf(row), () => []).add(row);
    }
    final bundles = [
      for (final entry in byId.entries)
        _Bundle(
          id: entry.key,
          pages: [...entry.value]..sort((a, b) => pageNumberOf(a).compareTo(pageNumberOf(b))),
        ),
    ];
    bundles.sort((a, b) => a.pages.first.createdAt.compareTo(b.pages.first.createdAt));
    return bundles;
  }

  int get _pagesInCurrent {
    if (_bundleId == null) return 0;
    return _held.where((row) => bundleIdOf(row) == _bundleId).length;
  }

  /// Puts a stranded sheet back in the queue and lets the next sync run take it.
  ///
  /// Nothing is uploaded from here — the invariant that a capture screen holds no
  /// network client is why the queue and the uploader are separate files, and
  /// pressing this only rewrites local rows. The bytes already in object storage
  /// are kept, so a revived page resumes at the step it reached.
  Future<void> _retry(_Bundle bundle) async {
    final revived = await _sheets.retryBundle(bundle.id);
    if (revived > 0 && mounted) await context.read<SyncCubit>().syncNow();
    if (mounted) await _load();
  }

  /// Swap a page with its neighbour. Only offered while the sheet is still here — once
  /// it is handed in, the server's numbering is what the reviewer's page rail counts.
  Future<void> _move(_Bundle bundle, int from, int to) async {
    final order = [for (final page in bundle.pages) page.sha256];
    if (to < 0 || to >= order.length) return;
    final moved = order.removeAt(from);
    order.insert(to, moved);
    await _sheets.reorderBundle(bundle.id, order);
    await _load();
  }

  /// Offer the camera or the gallery.
  ///
  /// The gallery is here because the photograph often already exists: a worker
  /// snapped the register while the last signature was being collected, or the
  /// activity ran yesterday. Refusing to look at it would mean re-photographing a
  /// sheet that may no longer be in the room.
  ///
  /// No new permission for it: `image_picker` uses the Android Photo Picker, which
  /// grants access to the one file chosen and nothing else. That matters here — this
  /// app removed `RECORD_AUDIO` rather than hold a permission with no feature behind
  /// it, and a blanket photo-library grant would be the same mistake.
  Future<void> _addSheet() async {
    final l10n = AppLocalizations.of(context);
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(AppSpacing.m),
              child: Text(l10n.sheetChooseSource, style: Theme.of(context).textTheme.titleMedium),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_rounded),
              title: Text(l10n.sheetFromCamera),
              onTap: () => Navigator.of(context).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: Text(l10n.sheetFromGallery),
              onTap: () => Navigator.of(context).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    await _capture(source);
  }

  Future<void> _capture(ImageSource source) async {
    final l10n = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final shot = await _picker.pickImage(
        source: source,
        // Big enough to read a hand-written column, small enough to leave a 2G
        // link on a single PUT. The server caps the object anyway, and a 12 MP
        // original of a piece of A4 buys nothing. Applied to a gallery pick too:
        // an old photograph on the phone may be far larger than a fresh capture.
        maxWidth: 2000,
        imageQuality: 85,
      );
      if (shot == null) return;
      final taken = await shot.readAsBytes();
      if (!mounted) return;

      // Nothing is queued until the worker has looked at it. Before this step the
      // first person to see whether the rows were readable was a reviewer on the
      // web, hours later, with no way to ask for another photograph.
      final bytes = await Navigator.of(context).push<Uint8List>(
        MaterialPageRoute<Uint8List>(builder: (_) => SheetReviewScreen(bytes: taken)),
      );
      // Backed out: they want another photograph, so reopen the same source rather
      // than dropping them back on the list with nothing to show for the tap.
      if (bytes == null) {
        if (mounted) setState(() => _busy = false);
        if (mounted) await _capture(source);
        return;
      }
      // The bundle is created on the first page and reused for every page after it,
      // so a sixteen-page register is one sheet rather than sixteen.
      final bundleId = _bundleId ??= newBundleId();
      final result = await _sheets.queueSheet(
        bytes: bytes,
        activityTitle: widget.activityTitle,
        communityId: widget.communityId,
        projectId: widget.projectId,
        activityLocation: widget.activityLocation,
        activitySource: widget.activitySource,
        activityRowId: widget.activityRowId,
        parkPath: widget.parkPath,
        bundleId: bundleId,
        pageNumber: (await _sheets.pagesOfBundle(bundleId)).length + 1,
      );
      await _load();
      if (!mounted) return;
      // Each outcome gets its own sentence. A refused photograph that said
      // "saved" would be the worst possible outcome here: the worker walks away
      // believing the sheet is on its way.
      final message = switch (result.outcome) {
        QueueOutcome.stored => l10n.sheetPageQueued(_pagesInCurrent),
        QueueOutcome.duplicate => l10n.sheetDuplicate,
        QueueOutcome.budgetFull => l10n.sheetStorageFullBody,
      };
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.titleOverride?.call(l10n) ?? l10n.sheetTitle)),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.gutter),
        children: [
          // The storage notice sits above everything, including the empty state:
          // the one moment it must not be missed is just before somebody takes a
          // photograph that will be refused.
          if (_usage case final MediaUsage usage) _StorageNotice(usage: usage),
          if (_held.isEmpty)
            EmptyState(
              icon: Icons.photo_camera_rounded,
              title: l10n.sheetEmptyTitle,
              message: widget.emptyBodyOverride?.call(l10n) ?? l10n.sheetEmptyBody,
            )
          else ...[
            Text(widget.explainerOverride?.call(l10n) ?? l10n.sheetExplainer,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppColors.inkMuted,
                    )),
            const SizedBox(height: AppSpacing.l),
            for (final bundle in _bundles)
              _BundleCard(
                bundle: bundle,
                onDisk: _onDisk,
                current: bundle.id == _bundleId,
                onMove: bundle.handedIn ? null : (from, to) => _move(bundle, from, to),
                onRetry: () => _retry(bundle),
              ),
          ],
        ],
      ),
      bottomNavigationBar: BottomActionBar(
        primary: BigPrimaryButton(
          // The label counts, because "photograph the sheet" after four pages reads as
          // if the first four did not happen.
          label: _pagesInCurrent == 0
              ? l10n.sheetPhotograph
              : l10n.sheetPhotographNextPage(_pagesInCurrent + 1),
          icon: Icons.photo_camera_rounded,
          busy: _busy,
          onPressed: _busy ? null : _addSheet,
        ),
        // Only once a sheet is under way. Without it, the next sheet photographed
        // would join the last one — and two registers merged into one record is a
        // worse error than two records for one register.
        secondary: _pagesInCurrent == 0
            ? null
            : TextButton.icon(
                onPressed: _busy ? null : () => setState(() => _bundleId = null),
                icon: const Icon(Icons.note_add_outlined),
                label: Text(l10n.sheetStartNew),
              ),
      ),
    );
  }
}

/// One sheet's pages, held together.
class _Bundle {
  const _Bundle({required this.id, required this.pages});

  final String id;
  final List<MediaIndexEntry> pages;

  /// True once the sheet has reached the server. A page added after this is appended
  /// to the record rather than parked as a second sheet, so the card says "handed in"
  /// and still accepts pages.
  bool get handedIn => pages.any((page) => page.uploadState == MediaUploadState.parked);
}

/// A sheet as a card, its pages listed inside it.
///
/// One card per sheet rather than one row per photograph, because the worker's unit is
/// the sheet: "the Dambam register, 16 pages, waiting to send" is the sentence they
/// need, and sixteen identical "Waiting to send" rows is not.
class _BundleCard extends StatelessWidget {
  const _BundleCard({
    required this.bundle,
    required this.onDisk,
    required this.current,
    this.onMove,
    this.onRetry,
  });

  final _Bundle bundle;
  final Set<String> onDisk;

  /// Puts a stranded sheet back in the queue. Offered only when a page has
  /// actually given up — a "Send again" beside a sheet that is simply waiting
  /// would invite a worker to press it instead of trusting the queue.
  final VoidCallback? onRetry;

  /// The sheet pages are currently being added to — worth marking, because the primary
  /// button's "Photograph page 5" refers to exactly this one.
  final bool current;

  /// Null once the sheet is handed in: the server's page numbering is what the
  /// reviewer's rail counts from then on, and renumbering here would disagree with it.
  final void Function(int from, int to)? onMove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final attention =
        bundle.pages.any((page) => page.uploadState == MediaUploadState.needsAttention);
    final (label, icon) = switch ((bundle.handedIn, attention)) {
      (true, _) => (l10n.sheetStateHandedIn, Icons.check_circle_rounded),
      (_, true) => (l10n.sheetStateNeedsAttention, Icons.error_outline_rounded),
      _ => (l10n.sheetStateWaiting, Icons.schedule_send_rounded),
    };
    final bytes = bundle.pages
        .where((page) => onDisk.contains(page.sha256))
        .fold<int>(0, (sum, page) => sum + page.bytes);

    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.s),
      shape: current
          ? RoundedRectangleBorder(
              side: const BorderSide(color: AppColors.noticeAction),
              borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: Icon(icon, color: AppColors.inkMuted),
            title: Text(l10n.sheetPageCount(bundle.pages.length)),
            subtitle: Text(bytes == 0 ? l10n.sheetPrunedFreed : '$label · ${l10n.sheetSize((bytes / 1024).round())}'),
          ),
          for (var index = 0; index < bundle.pages.length; index++)
            _PageRow(
              page: bundle.pages[index],
              number: index + 1,
              onDisk: onDisk.contains(bundle.pages[index].sha256),
              onUp: onMove == null || index == 0 ? null : () => onMove!(index, index - 1),
              onDown: onMove == null || index == bundle.pages.length - 1
                  ? null
                  : () => onMove!(index, index + 1),
            ),
          // Under the pages, not in the title row: the pages are what says which
          // one gave up, so the action reads as being about them.
          if (attention && onRetry != null)
            Padding(
              padding: const EdgeInsets.only(
                left: AppSpacing.s,
                right: AppSpacing.s,
                bottom: AppSpacing.xs,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: ValueKey('sheet-retry-${bundle.id}'),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(l10n.sheetSendAgain),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One page inside a sheet's card.
class _PageRow extends StatelessWidget {
  const _PageRow({
    required this.page,
    required this.number,
    required this.onDisk,
    this.onUp,
    this.onDown,
  });

  final MediaIndexEntry page;
  final int number;

  /// False once the local copy has been pruned. The row is kept on purpose — it is the
  /// dedup key and the record of what happened — so the size line has to stop claiming
  /// space that has been freed.
  final bool onDisk;
  final VoidCallback? onUp;
  final VoidCallback? onDown;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // Plain language for the worker, the raw reason only under details (M-UI-006).
    // Deliberately not `SyncStatusChip`: an upload is not a submission, and reusing the
    // sync palette would claim these states are the same four (M-UI-005).
    final label = switch (page.uploadState) {
      MediaUploadState.parked => l10n.sheetStateHandedIn,
      MediaUploadState.needsAttention => l10n.sheetStateNeedsAttention,
      _ => l10n.sheetStateWaiting,
    };
    return Padding(
      padding: const EdgeInsets.only(
        left: AppSpacing.m,
        right: AppSpacing.s,
        bottom: AppSpacing.xs,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${l10n.sheetPageLabel(number)} · $label',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.inkMuted),
            ),
          ),
          if (onUp != null || onDown != null) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
              tooltip: l10n.sheetPageMoveUp,
              onPressed: onUp,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.arrow_downward_rounded, size: 18),
              tooltip: l10n.sheetPageMoveDown,
              onPressed: onDown,
            ),
          ],
          if (page.lastError != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.info_outline_rounded, size: 18),
              tooltip: l10n.sheetDetails,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AlertDialog(
                  title: Text(l10n.sheetDetails),
                  content: Text(page.lastError!),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(l10n.actionDone),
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

/// "Getting full" at 80%, "full" at 100% (M-DATA-005, FR-M-030).
///
/// Silent below the threshold, deliberately: a banner a worker sees every day is
/// a banner they stop reading, and this one has to work on the day it matters.
///
/// **Not the sync palette** (M-UI-005). Running out of space is not a sync state,
/// so "getting full" is `noticeAction` violet. "Full" uses `statusAttention` red,
/// which is not a borrowing — red is `ThemeData.error` and so the app-wide colour
/// of a refusal, and a full budget genuinely refuses the next photograph.
class _StorageNotice extends StatelessWidget {
  const _StorageNotice({required this.usage});

  final MediaUsage usage;

  @override
  Widget build(BuildContext context) {
    if (!usage.warn) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    final full = usage.full;
    final colour = full ? AppColors.statusAttention : AppColors.noticeAction;
    final background =
        full ? AppColors.statusAttentionBg : AppColors.noticeActionBg;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.l),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.m),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(full ? Icons.error_outline_rounded : Icons.sd_storage_outlined,
                size: 20, color: colour),
            const SizedBox(width: AppSpacing.s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    full ? l10n.sheetStorageFullTitle : l10n.storageNearlyFull,
                    key: const ValueKey('storage-notice'),
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(color: colour),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    // A full budget never touches forms, and the worker is told
                    // so explicitly — the fear this notice would otherwise
                    // create is "my work is not being saved".
                    full ? l10n.sheetStorageFullBody : l10n.storageFreeSpaceHint,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: AppColors.ink),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
