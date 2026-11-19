/// Local submission state machine — authoritative on device (FRD-M §6.1),
/// vocabulary aligned with sync-contract v1 §4.
///
/// draft → queued → (push) → synced → underReview → approved
///                               ↘ needsAttention (rejected / redo_requested)
/// queued → needsAttention (server rejection at ingest) → fix → new linked
/// draft (never mutate the rejected row — M-DATA-003 `supersedes`).
///
/// Every state survives app kill and reboot (AC-M-SYS-020-A). The `name` of
/// each value is the string persisted in the submissions table.
enum SubmissionState {
  draft,
  queued,
  synced,
  underReview,
  needsAttention,
  approved,

  /// Terminal, and *settled* — this record was replaced by a newer one
  /// (contract §7.6). Distinct from the device's own notion of supersession in
  /// `MyWorkRepository._notSuperseded`, which infers it from a local `linkedTo`
  /// link: that only fires when the replacement row exists on **this** handset.
  /// A supersession decided server-side (a replacement pushed from another
  /// device, or a supervisor merge) arrives with no local link, so without this
  /// value it fell through `fromServerState`'s catch-all and rendered as
  /// "Needs a fix" — telling a worker to repair a record that was already
  /// settled without them.
  superseded;

  static SubmissionState fromName(String name) =>
      SubmissionState.values.firstWhere((s) => s.name == name);

  /// Contract §4 mapping — server states arriving via the inbox stream
  /// (and push results) onto the device vocabulary.
  static SubmissionState fromServerState(String serverState) =>
      switch (serverState) {
        'captured' || 'queued' => SubmissionState.queued,
        'synced' => SubmissionState.synced,
        'under_review' => SubmissionState.underReview,
        'approved' => SubmissionState.approved,
        'rejected' || 'redo_requested' => SubmissionState.needsAttention,
        'superseded' => SubmissionState.superseded,
        // An unrecognised state stays conservative: better to ask a worker to
        // look at a record than to file an unknown server verdict under "done".
        _ => SubmissionState.needsAttention,
      };
}
