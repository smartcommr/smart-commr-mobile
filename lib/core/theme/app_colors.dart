import 'package:flutter/material.dart';

/// SMART CoMM-R palette — generated from the Figma library
/// "SMART CoMM-R — Mobile" (file `lkRHzTr9wvHJCnpn4RTUuG`), collection
/// "SMART CoMM-R". That collection has a single mode, **Light**: there is no
/// dark theme in the design, which matches the v1 decision here (dark washes
/// out in direct sun).
///
/// Token names below keep the app's existing role names so the 50-odd files
/// that import this class keep compiling; the Figma variable each one now
/// carries is named in a trailing comment. Where the design reverses a
/// decision that was made from field conditions rather than taste, the comment
/// says so — those are the flagged conflicts, not silent drift.
abstract final class AppColors {
  // ---------------------------------------------------------------------------
  // Identity
  // ---------------------------------------------------------------------------

  /// `brand/navy`. **Changed by the redesign** (was `#06255E`, sampled from the
  /// master logo artwork). Shared byte-for-byte with `brand_navy` in
  /// android/app/src/main/res/values/brand_colors.xml — the OS splash, the
  /// window background and the Flutter splash must be the same colour or the
  /// cold start flashes between them. Both were changed together.
  static const brandNavy = Color(0xFF21295C);
  static const brandBlue = Color(0xFF065A82); // brand/blue
  static const brandTeal = Color(0xFF1C7293); // brand/teal
  static const brandGold = Color(0xFFF4A742); // brand/gold

  /// Kept from the pre-redesign palette: sampled from the master artwork and
  /// not represented in the Figma collection. Unused in code today.
  static const brandGreen = Color(0xFF008133);

  // ---------------------------------------------------------------------------
  // Brand UI
  //
  // The accent moves from a deep green (#0B6E4F) to the design's teal. In the
  // Figma that same teal is `brand/teal`, `text/accent` **and**
  // `status/synced-dot` — one hex doing three jobs, which would have meant teal
  // appearing all over the app for reasons unrelated to sync state, and "teal
  // means sent" quietly ceasing to be true.
  //
  // RESOLVED: the accent keeps the teal; **`synced` moved instead** (see the
  // status block). The teal container the design gave to `synced` is now the
  // accent's container, which is where it belongs once synced has left.
  // ---------------------------------------------------------------------------

  /// The **accent**: icon tints, focus rings, emphasis, links. This is what all
  /// ~16 `AppColors.primary` call sites actually mean.
  ///
  /// Note it is *not* what fills the primary button — the design runs two tones,
  /// and `button/primary` is [brandNavy] while `text/accent` is this teal. That
  /// distinction is expressed in `AppTheme`'s `filledButtonTheme` rather than by
  /// bending `ColorScheme.primary`, which also drives focus and selection and is
  /// correctly teal.
  static const primary = Color(0xFF1C7293); // text/accent, brand/teal
  static const primaryDark = Color(0xFF065A82); // brand/blue
  static const primaryContainer = Color(0xFFDCF0F6); // the design's teal tint
  static const onPrimaryContainer = Color(0xFF0F5A73);

  /// Fills for the design's five button tones. They mostly reuse colours
  /// defined elsewhere in this file rather than introducing new ones:
  /// `button/primary` is the brand navy, `button/submit` is the approved green,
  /// `button/destructive` is the attention pair.
  static const ctaPrimary = brandNavy;
  static const ctaSubmit = Color(0xFF2F7D4F);

  /// The design collapses "warm accent" and "pending amber" into one family.
  /// `secondary` therefore now equals [statusPending]; before the redesign they
  /// were deliberately distinct ambers.
  static const secondary = Color(0xFF92600C); // status/pending-fg
  static const secondaryContainer = Color(0xFFFDF0D5); // status/pending-bg

  // ---------------------------------------------------------------------------
  // Surfaces
  //
  // CONFLICT (flagged): `surface` was a warm off-white (#FBF9F4) picked against
  // glare at 38 °C. The design's canvas is a cool light grey. Less severe than
  // pure white would have been, but it is still the anti-glare choice being
  // reversed, and it wants the sunlight test in DESIGN_SYSTEM.md §6.
  // ---------------------------------------------------------------------------

  static const surface = Color(0xFFEEF1F4); // bg/canvas
  static const surfaceCard = Color(0xFFFFFFFF); // bg/surface
  static const surfaceDim = Color(0xFFE6EAEF); // bg/surface-3
  static const outline = Color(0xFFCFD4DD); // border/strong
  static const outlineFaint = Color(0xFFE2E5EA); // border/default

  // ---------------------------------------------------------------------------
  // Text
  //
  // CONFLICT (resolved against the design): the design's third grey,
  // `text/tertiary`, is not used at all. It failed twice — first for text, at
  // 2.78:1 on the canvas, then for icons under the sunlight check. See
  // [inkFaint].
  //
  // The practical consequence: this palette has **two** usable greys, not
  // three. The canvas is light enough that no third step between #565D70 and
  // the background clears 4.5:1 — so where the design shows three levels of
  // grey, the app renders two and leans on size and weight for the rest.
  // ---------------------------------------------------------------------------

  static const ink = Color(0xFF1A1D2B); // text/primary
  static const inkMuted = Color(0xFF565D70); // text/secondary

  /// `text/tertiary`. **Unused, and kept only to record why.**
  ///
  /// Banned for text first, on 2.78:1 against the canvas. Then the sunlight
  /// check (tool/sunlight_test.py, run against real device captures) found it
  /// was the weakest pair on any screen as an *icon* too: 3.15:1 on a white
  /// card indoors — barely over the 3:1 non-text minimum — falling to **1.92:1**
  /// under §6's 50% overlay. The concrete case was the password field's reveal
  /// toggle, which a worker taps straight after a failed sign-in and would not
  /// be able to see outdoors.
  ///
  /// Use [inkMuted] instead: 5.80:1 on the canvas, 2.56:1 in sun.
  static const inkFaint = Color(0xFF8B91A2);
  static const onBrand = Color(0xFFFFFFFF); // text/on-brand
  static const onBrandMuted = Color(0xB3FFFFFF); // text/on-brand-muted

  // ---------------------------------------------------------------------------
  // Status (M-UI-005) — always paired with an icon + label, never colour alone.
  //
  // The design changed every value but kept every meaning: Pending amber,
  // Needs-attention red, Approved green — and Synced, see below.
  //
  // `…Dot` is new: the design's chip carries a small colour dot alongside the
  // label. It is additive here. The icon stays, because a 7 px dot is colour
  // alone and that is exactly what M-SYS-041 forbids.
  // ---------------------------------------------------------------------------

  static const statusPending = Color(0xFF92600C);
  static const statusPendingBg = Color(0xFFFDF0D5);
  static const statusPendingDot = Color(0xFFD9932A);

  /// **Synced is navy, not the design's teal.** The Figma assigns one hex
  /// (#1C7293) to `brand/teal`, `text/accent` and `status/synced-dot` at once.
  /// Keeping all three would have put the "sent" colour on every screen as
  /// ordinary accent work, and a colour that appears everywhere cannot also
  /// mean one specific thing — which is M-UI-005's entire job.
  ///
  /// Salim's call: keep the accent teal, move synced. Navy was chosen by
  /// measurement rather than by eye. Against the teal accent it is ΔE 42 (CIE76)
  /// where the nearest alternatives managed 21–26, and unlike every blue
  /// candidate it has no confusable neighbour among the colours it can share a
  /// screen with — notably the quadrant palette, which co-occurs with a sync
  /// chip on the stakeholder list (`stakeholders_screen.dart`). Contrast is
  /// 11.1:1 on its own tint and 6.4:1 for the dot.
  ///
  /// It sits in the navy *family* on purpose — a sent record has reached the
  /// system this app belongs to — but it is deliberately **not** [brandNavy]
  /// itself. That exact hex already fills the primary CTA on nearly every
  /// screen; reusing it here would be one colour doing three jobs, which is the
  /// very thing this deviation exists to avoid. ΔE 16 from the CTA navy is
  /// enough to read as a different thing, while staying ΔE 41 from the accent.
  ///
  /// (The confusion risk against the CTA was small either way — the chip's
  /// dominant surface is its pale tint, ΔE 78 from a solid navy slab — but an
  /// exact collision is free to avoid, so it was.)
  static const statusSynced = Color(0xFF313C86);
  static const statusSyncedBg = Color(0xFFE3E7F5);
  static const statusSyncedDot = Color(0xFF3B4A9E);

  static const statusAttention = Color(0xFFA52C22);
  static const statusAttentionBg = Color(0xFFFBE4E1);
  static const statusAttentionDot = Color(0xFFC1362B);

  static const statusApproved = Color(0xFF226B41);
  static const statusApprovedBg = Color(0xFFDCF2E5);
  static const statusApprovedDot = Color(0xFF2F7D4F);

  /// `status/neutral-*` — draft, and the superseded/settled states.
  static const statusDraft = Color(0xFF4A5162);
  static const statusDraftBg = Color(0xFFEAEDF1);
  static const statusDraftDot = Color(0xFF8B91A2);

  // ---------------------------------------------------------------------------
  // Tinted borders (`border/*-soft|strong|intense`). Used by the design for
  // card outlines that echo a status or category without restating it in fill.
  // ---------------------------------------------------------------------------

  static const borderTealSoft = Color(0x441C7293);
  static const borderAmberSoft = Color(0x44D9932A);
  static const borderAmberStrong = Color(0x55D9932A);
  static const borderAmberIntense = Color(0x66D9932A);
  static const borderGreenSoft = Color(0x442F7D4F);
  static const borderGreenStrong = Color(0x552F7D4F);
  static const borderRedSoft = Color(0x44C1362B);
  static const borderRedStrong = Color(0x55C1362B);
  static const whiteSoft = Color(0x40FFFFFF);

  // ---------------------------------------------------------------------------
  // Programme categories (Mobilization · Monitoring · Reporting) — the tint on a
  // capture-grid tool tile's icon plate.
  //
  // The Figma paints these teal / **amber** / **green**. Measured, its amber
  // plate is ΔE 0.0 from [statusPendingBg] and its green plate ΔE 0.0 from
  // [statusApprovedBg] — not close, the same colours. The capture grid also
  // carries the sync badge, so a worker with three captures queued would see an
  // amber badge above a field of amber "Monitoring" plates meaning nothing of
  // the kind.
  //
  // So Mobilization keeps the design's teal (which is the accent family, and
  // safe now that Synced has moved to navy) and the other two shift to hues the
  // status palette does not use — ΔE 42+ from every status colour, contrast
  // 5.4–6.5 on their own plates.
  //
  // These share values with the quadrant palette below. That is tolerable and
  // deliberate rather than sloppy: quadrants appear only on stakeholder screens
  // and categories only on the capture grid, so the two never meet. They are
  // separate constants precisely so a change to one cannot drag the other.
  //
  // Colour never carries the category alone — every tile sits under a named
  // section header and behind a named filter chip (M-SYS-041).
  // ---------------------------------------------------------------------------

  static const categoryMobilization = Color(0xFF0F5A73); // teal
  static const categoryMobilizationBg = Color(0xFFDCF0F6);
  static const categoryMonitoring = Color(0xFF4338CA); // indigo
  static const categoryMonitoringBg = Color(0xFFE0E7FF);
  static const categoryReporting = Color(0xFFA21CAF); // plum
  static const categoryReportingBg = Color(0xFFFAE8FF);

  // ---------------------------------------------------------------------------
  // Influence–Interest quadrants (M-MOB05-020). Deliberately separate from the
  // status family: a stakeholder's quadrant is not a sync state. Retained from
  // the pre-redesign palette pending extraction of the Figma `quadrant/card`
  // component's own colours.
  // ---------------------------------------------------------------------------

  static const quadrantKey = Color(0xFF4338CA); // indigo
  static const quadrantKeyBg = Color(0xFFE0E7FF);
  static const quadrantSatisfied = Color(0xFF0369A1); // sky blue
  static const quadrantSatisfiedBg = Color(0xFFE0F2FE);
  static const quadrantInformed = Color(0xFFA21CAF); // magenta
  static const quadrantInformedBg = Color(0xFFFAE8FF);
  static const quadrantMonitor = Color(0xFF475569); // slate
  static const quadrantMonitorBg = Color(0xFFE2E8F0);

  // ---------------------------------------------------------------------------
  // Advisory notices (MOB-09 §H). Separate from the status colours for the same
  // reason the quadrants are: those four mean **sync state** wherever they
  // appear, and "your priorities are confirmed" is not a sync state.
  // `noticeSettled` also dresses the superseded chip.
  // ---------------------------------------------------------------------------

  static const noticeAction = Color(0xFF6D28D9); // violet
  static const noticeActionBg = Color(0xFFEDE9FE);
  static const noticeSettled = Color(0xFF334155); // slate-blue
  static const noticeSettledBg = Color(0xFFE8EDF4);
}
