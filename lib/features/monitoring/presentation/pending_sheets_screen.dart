import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import '../../../core/db/app_database.dart';
import '../../../core/media/attendance_sheet_queue.dart';
import '../../../core/media/media_vault.dart';
import '../../../core/sync/sync_engine.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/app_dates.dart';
import '../../../core/widgets/big_primary_button.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../l10n/gen/app_localizations.dart';

/// Every photographed sheet the server has not received yet, in one place.
///
/// **Why this screen exists at all.** A sheet is photographed *inside* a MON-04 or
/// REP-03 form, and until now that form was the only place its progress could be
/// seen. Close the form and the photograph was still on the phone, still queued,
/// still retrying on the ladder — and invisible: Storage showed a count, My Work
/// showed nothing (a photograph rides no submission), and a worker who wanted to
/// know "did the register get through?" had to reopen the tool it was taken in and
/// remember which one. This is that question answered from the More tab.
///
/// **What it does not do.** It holds no network client — the invariant that no
/// capture-side screen can reach the API is what keeps [AttendanceSheetQueue] and
/// the uploader separate files. "Send now" rewrites local rows and asks the sync
/// engine for a run, exactly as the capture screen's "Send again" does. It also
/// never types a sheet in: a photograph's transcription happens on a screen big
/// enough to do it honestly, and that is the web.
///
/// Handed-in sheets are not listed. The server has them, the reviewer's screen is
/// where they live now, and a list that mixed "done" with "still here" would make
/// a worker read every card to find the one that matters.
class PendingSheetsScreen extends StatefulWidget {
  const PendingSheetsScreen({super.key});

  @override
  State<PendingSheetsScreen> createState() => _PendingSheetsScreenState();
}

class _PendingSheetsScreenState extends State<PendingSheetsScreen> {
  late final AttendanceSheetQueue _sheets = GetIt.instance<AttendanceSheetQueue>();
  late final MediaVault _vault = GetIt.instance<MediaVault>();

  List<MediaIndexEntry> _held = const [];

  /// Which held pages still have their bytes. A row whose file is gone cannot be
  /// sent, and saying so beats a card that promises a retry it cannot make.
  Set<String> _onDisk = const {};

  /// Decrypted first-page bytes, by digest. The vault holds ciphertext, so a
  /// thumbnail costs a decrypt; done once per digest and kept for the screen's life.
  final Map<String, Uint8List?> _thumbs = {};
  StreamSubscription<SyncRunState>? _runs;
  bool _loaded = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
    // A run finishing is the moment a card's state changes, so refresh on that
    // discrete event rather than holding a drift `watch()` open — the same shape
    // My Work uses, for the same reason.
    _runs = GetIt.instance<SyncEngine>().runs.listen((run) {
      if (!run.running) _load();
    });
  }

  @override
  void dispose() {
    _runs?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final held = await _sheets.pendingSheets();
    final present = <String>{};
    for (final row in held) {
      if (await File(row.path).exists()) present.add(row.sha256);
    }
    if (!mounted) return;
    setState(() {
      _held = held;
      _onDisk = present;
      _loaded = true;
    });
    // Thumbnails after the list, not before it: the cards should appear at once and
    // the pictures fill in, rather than the whole screen waiting on sixteen decrypts.
    for (final bundle in _bundles) {
      final first = bundle.pages.first;
      if (_thumbs.containsKey(first.sha256) || !present.contains(first.sha256)) continue;
      final bytes = await _vault.read(first.path);
      if (!mounted) return;
      setState(() => _thumbs[first.sha256] = bytes);
    }
  }

  /// Held pages grouped into the sheets they belong to, newest sheet first — the one
  /// a worker just photographed is the one they came here about.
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
    bundles.sort((a, b) => b.pages.first.createdAt.compareTo(a.pages.first.createdAt));
    return bundles;
  }

  /// One sheet, straight away. Local rows only, then a sync run — nothing here uploads.
  Future<void> _send(_Bundle bundle) async {
    final l10n = AppLocalizations.of(context);
    final revived = await _sheets.retryBundle(bundle.id);
    if (!mounted) return;
    if (revived > 0) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.pendingSheetsQueued(revived))));
      await GetIt.instance<SyncEngine>().syncNow();
    }
    if (mounted) await _load();
  }

  Future<void> _sendAll() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _sending = true);
    try {
      final revived = await _sheets.retryAllHeld();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.pendingSheetsQueued(revived))));
      if (revived > 0) await GetIt.instance<SyncEngine>().syncNow();
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Delete one sheet from the phone, after asking — the way out for a sheet the
  /// server will never take (see [AttendanceSheetQueue.discardBundle]). Offered on
  /// every held sheet, not only a refused one: a worker who photographed the wrong
  /// register should not have to wait for it to fail first.
  Future<void> _discard(_Bundle bundle) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.pendingSheetsDiscardTitle),
        content: Text(l10n.pendingSheetsDiscardBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            key: const ValueKey('pending-discard-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.statusAttention),
            child: Text(l10n.pendingSheetsDiscard),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final discarded = await _sheets.discardBundle(bundle.id);
    if (!mounted) return;
    if (discarded > 0) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.pendingSheetsDiscarded)));
    }
    await _load();
  }

  void _open(_Bundle bundle) {
    final bytes = _thumbs[bundle.pages.first.sha256];
    if (bytes == null) return;
    showDialog<void>(
      context: context,
      builder: (_) => Dialog.fullscreen(
        child: Stack(
          children: [
            // Pinch-zoom to check it is the right register before sending it again.
            InteractiveViewer(
              maxScale: 6,
              child: Center(child: Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true)),
            ),
            Positioned(
              top: AppSpacing.s,
              right: AppSpacing.s,
              child: SafeArea(
                child: IconButton.filledTonal(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final bundles = _bundles;
    final hausa = !AppDates.intlKnows(Localizations.localeOf(context).languageCode);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.pendingSheetsTitle)),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : bundles.isEmpty
              ? EmptyState(
                  icon: Icons.cloud_done_outlined,
                  message: l10n.pendingSheetsEmpty,
                  settled: true,
                )
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.gutter),
                  children: [
                    Text(
                      l10n.pendingSheetsSubtitle,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted),
                    ),
                    const SizedBox(height: AppSpacing.m),
                    for (final bundle in bundles)
                      _BundleCard(
                        bundle: bundle,
                        onDisk: _onDisk,
                        thumbnail: _thumbs[bundle.pages.first.sha256],
                        hausa: hausa,
                        onSend: () => _send(bundle),
                        onDiscard: () => _discard(bundle),
                        onOpen: () => _open(bundle),
                      ),
                  ],
                ),
      bottomNavigationBar: !_loaded || bundles.isEmpty
          ? null
          : BottomActionBar(
              primary: BigPrimaryButton(
                key: const ValueKey('pending-send-all'),
                label: l10n.pendingSheetsSendAllNow,
                icon: Icons.cloud_upload_outlined,
                busy: _sending,
                onPressed: _sending ? null : _sendAll,
              ),
            ),
    );
  }
}

/// One sheet's held pages.
class _Bundle {
  const _Bundle({required this.id, required this.pages});

  final String id;
  final List<MediaIndexEntry> pages;

  bool get attention => pages.any((page) => page.uploadState == MediaUploadState.needsAttention);

  /// The raw server reason from the page that gave up, if any — shown only under
  /// details (M-UI-006); the card itself speaks plainly.
  String? get lastError {
    for (final page in pages) {
      if (page.lastError != null) return page.lastError;
    }
    return null;
  }

  Map<String, dynamic> get context => pages.first.contextJson == null
      ? const <String, dynamic>{}
      : jsonDecode(pages.first.contextJson!) as Map<String, dynamic>;

  String? get activityTitle => context['activity_title'] as String?;

  bool get isPayment => parkPathOf(pages.first) == kParkPaymentSheet;
}

class _BundleCard extends StatelessWidget {
  const _BundleCard({
    required this.bundle,
    required this.onDisk,
    required this.thumbnail,
    required this.hausa,
    required this.onSend,
    required this.onDiscard,
    required this.onOpen,
  });

  final _Bundle bundle;
  final Set<String> onDisk;
  final Uint8List? thumbnail;
  final bool hausa;
  final VoidCallback onSend;
  final VoidCallback onDiscard;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final gone = bundle.pages.every((page) => !onDisk.contains(page.sha256));
    // Plain language, and deliberately not `SyncStatusChip`: an upload is not a
    // submission and these are not the four sync states (M-UI-005).
    final (label, colour) = switch ((gone, bundle.attention)) {
      (true, _) => (l10n.pendingSheetsImageMissing, AppColors.statusAttention),
      (_, true) => (l10n.sheetStateNeedsAttention, AppColors.statusAttention),
      _ => (l10n.sheetStateWaiting, AppColors.inkMuted),
    };
    final kind = bundle.isPayment ? l10n.pendingSheetsKindPayment : l10n.pendingSheetsKindAttendance;

    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.s),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Thumbnail(bytes: thumbnail, gone: gone, onTap: onOpen),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(kind, style: theme.textTheme.labelMedium?.copyWith(color: AppColors.inkMuted)),
                      Text(
                        bundle.activityTitle ?? kind,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '${l10n.sheetPageCount(bundle.pages.length)} · $label',
                        style: theme.textTheme.bodySmall?.copyWith(color: colour),
                      ),
                      Text(
                        l10n.pendingSheetsPhotographedOn(AppDates.long(bundle.pages.first.createdAt, l10n, hausa: hausa)),
                        style: theme.textTheme.bodySmall?.copyWith(color: AppColors.inkMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            // An OverflowBar, not a Row: three labelled buttons do not fit a 360dp
            // phone in Hausa, and a bar stacks them instead of overflowing.
            OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              children: [
                if (bundle.lastError != null)
                  TextButton.icon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => AlertDialog(
                        title: Text(l10n.sheetDetails),
                        content: Text(bundle.lastError!),
                        actions: [
                          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.actionDone)),
                        ],
                      ),
                    ),
                    icon: const Icon(Icons.info_outline_rounded, size: 18),
                    label: Text(l10n.sheetDetails),
                  ),
                // Offered on a sheet whose bytes are gone too: that card can never
                // be sent, and before this it could not be cleared either.
                TextButton.icon(
                  key: ValueKey('pending-discard-${bundle.id}'),
                  onPressed: onDiscard,
                  style: TextButton.styleFrom(foregroundColor: AppColors.statusAttention),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: Text(l10n.pendingSheetsDiscard),
                ),
                // Offered on a waiting sheet too, unlike the capture screen's "Send
                // again": a worker came here *because* waiting was not good enough.
                // A sheet whose bytes are gone gets no button — there is nothing
                // left to send, and a retry would only fail again.
                if (!gone)
                  TextButton.icon(
                    key: ValueKey('pending-send-${bundle.id}'),
                    onPressed: onSend,
                    icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                    label: Text(l10n.pendingSheetsSendNow),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.bytes, required this.gone, required this.onTap});

  final Uint8List? bytes;
  final bool gone;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final placeholder = Icon(
      gone ? Icons.broken_image_rounded : Icons.image_outlined,
      color: AppColors.inkFaint,
      size: 28,
    );
    return GestureDetector(
      onTap: bytes == null ? null : onTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
        child: Container(
          width: 72,
          height: 96,
          color: AppColors.surfaceDim,
          child: bytes == null
              ? Center(child: placeholder)
              // Decoded small: sixteen full-size register photographs decoded for
              // a list is what makes a screen like this stutter.
              : Image.memory(
                  bytes!,
                  fit: BoxFit.cover,
                  cacheWidth: 216,
                  gaplessPlayback: true,
                  // A file that will not decode is a broken image, not an exception
                  // thrown out of the codec on every frame.
                  errorBuilder: (_, __, ___) => Center(child: placeholder),
                ),
        ),
      ),
    );
  }
}
