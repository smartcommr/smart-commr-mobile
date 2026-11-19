import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/db/app_database.dart';
import '../../../core/media/activity_photo_queue.dart';
import '../../../core/media/attendance_sheet_queue.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../l10n/gen/app_localizations.dart';

/// REP-05's "Activity pictures" (Phase 27, backend phase 49).
///
/// The worker's pictures of the activity itself — the meeting, the venue, the
/// people. They are not a form answer (contract §7.18): each is held in the
/// encrypted vault against this report's id, and the uploader hands them in after
/// the report itself has been pushed. On the server they print in the report's
/// "Activity pictures" section of the Word and PDF exports, and in the activity's
/// gallery on the web.
///
/// A picture can be removed or re-captioned until it has been sent; after that the
/// server holds it, and the tile says so instead of offering an edit that would
/// silently disagree with it.
class ActivityPicturesScreen extends StatefulWidget {
  const ActivityPicturesScreen({
    super.key,
    required this.queue,
    required this.submissionId,
    this.picker,
  });

  final ActivityPhotoQueue queue;

  /// The report's draft id — which is also its push `client_uuid`.
  final String submissionId;

  /// Injectable for tests; the real one otherwise.
  final ImagePicker? picker;

  @override
  State<ActivityPicturesScreen> createState() => _ActivityPicturesScreenState();
}

class _ActivityPicturesScreenState extends State<ActivityPicturesScreen> {
  late final ImagePicker _picker = widget.picker ?? ImagePicker();
  List<MediaIndexEntry> _photos = const [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final photos = await widget.queue.photosFor(widget.submissionId);
    if (!mounted) return;
    setState(() {
      _photos = photos;
      _loading = false;
    });
  }

  Future<void> _add(ImageSource source) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (_photos.length >= kMaxActivityPhotos) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.activityPicturesLimit(kMaxActivityPhotos))));
      return;
    }
    setState(() => _busy = true);
    try {
      // Same sizing as a photographed sheet: plenty for a printed half-page, and a
      // single PUT on a poor link.
      final List<XFile> shots;
      if (source == ImageSource.camera) {
        final shot = await _picker.pickImage(source: source, maxWidth: 2000, imageQuality: 85);
        shots = shot == null ? const [] : [shot];
      } else {
        shots = await _picker.pickMultiImage(maxWidth: 2000, imageQuality: 85);
      }
      var room = kMaxActivityPhotos - _photos.length;
      for (final shot in shots) {
        if (room <= 0) {
          messenger.showSnackBar(SnackBar(content: Text(l10n.activityPicturesLimit(kMaxActivityPhotos))));
          break;
        }
        final Uint8List bytes = await shot.readAsBytes();
        final result = await widget.queue.add(widget.submissionId, bytes);
        switch (result.outcome) {
          case QueueOutcome.stored:
            room--;
          case QueueOutcome.duplicate:
            messenger.showSnackBar(SnackBar(content: Text(l10n.activityPicturesDuplicate)));
          case QueueOutcome.budgetFull:
            messenger.showSnackBar(SnackBar(content: Text(l10n.activityPicturesBudgetFull)));
            room = 0;
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
      await _reload();
    }
  }

  Future<void> _editCaption(MediaIndexEntry row) async {
    final l10n = AppLocalizations.of(context);
    final controller = TextEditingController(text: captionOf(row));
    final caption = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.activityPicturesCaption),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 500,
          maxLines: 3,
          minLines: 1,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(hintText: l10n.activityPicturesCaptionHint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.actionCancel)),
          FilledButton(onPressed: () => Navigator.of(context).pop(controller.text), child: Text(l10n.actionSave)),
        ],
      ),
    );
    controller.dispose();
    if (caption == null) return;
    await widget.queue.setCaption(row.sha256, caption);
    await _reload();
  }

  Future<void> _remove(MediaIndexEntry row) async {
    final l10n = AppLocalizations.of(context);
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(l10n.activityPicturesRemoveConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(l10n.actionCancel)),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(l10n.activityPicturesRemove)),
        ],
      ),
    );
    if (sure != true) return;
    await widget.queue.remove(row.sha256);
    await _reload();
  }

  Future<void> _view(MediaIndexEntry row) async {
    final bytes = await widget.queue.bytesOf(row);
    if (bytes == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(child: InteractiveViewer(maxScale: 5, child: Center(child: Image.memory(bytes)))),
            SafeArea(
              child: IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: () => Navigator.of(context).pop(),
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
    final textTheme = Theme.of(context).textTheme;
    final full = _photos.length >= kMaxActivityPhotos;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.activityPicturesTitle)),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(AppSpacing.gutter),
                children: [
                  Text(l10n.activityPicturesHint, style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted)),
                  const SizedBox(height: AppSpacing.m),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          key: const ValueKey('activity-pictures-take'),
                          onPressed: _busy || full ? null : () => _add(ImageSource.camera),
                          icon: const Icon(Icons.photo_camera_rounded),
                          label: Text(l10n.activityPicturesTake),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.s),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const ValueKey('activity-pictures-choose'),
                          onPressed: _busy || full ? null : () => _add(ImageSource.gallery),
                          icon: const Icon(Icons.photo_library_rounded),
                          label: Text(l10n.activityPicturesChoose),
                        ),
                      ),
                    ],
                  ),
                  if (_busy) const Padding(padding: EdgeInsets.only(top: AppSpacing.s), child: LinearProgressIndicator()),
                  const SizedBox(height: AppSpacing.m),
                  Text(l10n.activityPicturesCount(_photos.length), style: textTheme.titleSmall),
                  const SizedBox(height: AppSpacing.s),
                  if (_photos.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: AppSpacing.l),
                      child: Text(l10n.activityPicturesEmpty, textAlign: TextAlign.center, style: textTheme.bodyMedium?.copyWith(color: AppColors.inkMuted)),
                    )
                  else
                    GridView.count(
                      crossAxisCount: 2,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: AppSpacing.s,
                      crossAxisSpacing: AppSpacing.s,
                      childAspectRatio: 0.78,
                      children: [
                        for (final row in _photos)
                          _PictureTile(
                            key: ValueKey('activity-picture-${row.sha256}'),
                            row: row,
                            queue: widget.queue,
                            onView: () => _view(row),
                            onCaption: () => _editCaption(row),
                            onRemove: () => _remove(row),
                          ),
                      ],
                    ),
                ],
              ),
      ),
    );
  }
}

class _PictureTile extends StatelessWidget {
  const _PictureTile({
    super.key,
    required this.row,
    required this.queue,
    required this.onView,
    required this.onCaption,
    required this.onRemove,
  });

  final MediaIndexEntry row;
  final ActivityPhotoQueue queue;
  final VoidCallback onView;
  final VoidCallback onCaption;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;
    final sent = row.uploadState == MediaUploadState.parked;
    final caption = captionOf(row);
    return Material(
      color: AppColors.surfaceCard,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusCard),
        side: const BorderSide(color: AppColors.outlineFaint, width: AppSpacing.strokeHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: InkWell(
              onTap: onView,
              child: FutureBuilder<Uint8List?>(
                future: queue.bytesOf(row),
                builder: (context, snapshot) => snapshot.data == null
                    ? const ColoredBox(color: AppColors.outlineFaint, child: Center(child: Icon(Icons.image_rounded, color: AppColors.inkMuted)))
                    : Image.memory(snapshot.data!, fit: BoxFit.cover, cacheWidth: 400),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.s, AppSpacing.xs, AppSpacing.xs, 0),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: sent ? null : onCaption,
                    child: Text(
                      caption.isEmpty ? (sent ? '' : l10n.activityPicturesAddCaption) : caption,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: caption.isEmpty ? AppColors.inkMuted : null),
                    ),
                  ),
                ),
                if (!sent)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: l10n.activityPicturesRemove,
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: onRemove,
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.s, 0, AppSpacing.s, AppSpacing.xs),
            child: Row(
              children: [
                Icon(sent ? Icons.cloud_done_rounded : Icons.schedule_rounded, size: 14, color: AppColors.inkMuted),
                const SizedBox(width: AppSpacing.xs),
                Text(sent ? l10n.activityPicturesSent : l10n.activityPicturesWaiting, style: textTheme.labelSmall?.copyWith(color: AppColors.inkMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
