# SMART CoMM-R Design System

> **The mantra:** *Will this work for a woman with secondary-school education, walking between compounds in 38-degree heat, with no signal, holding her phone in one hand and a child's vaccination card in the other?*

Every component, token, and pattern below exists to make the answer "yes". When in doubt on any design decision, re-ask the mantra — it outranks aesthetics, convention, and personal taste.

---

## 1. Principles (with the rules they produce)

### One decision per screen
A walking, distracted, one-handed user can hold exactly one question in mind. So: wizards page one concern at a time; forms never stack unrelated inputs; every screen has **one** bottom-docked primary action (M-UI-001). If a screen needs two primary buttons, it's two screens.

### The thumb owns the bottom third
One hand holds the phone; the other holds a vaccination card. Primary actions, Next/Back, and steppers live in the bottom action bar. Nothing essential lives in a top corner. Destructive actions get a confirm sheet — sheets rise to the thumb.

### Sunlight is the default lighting
38 °C noon, scratched screen protector. So: near-black text, no grey-on-grey, no thin fonts. **Light theme only** — dark themes wash out outdoors, and the Figma collection ships a single Light mode, so both sides now agree.

> Two clauses of this principle were **overridden by the redesign** and are open conflicts, not settled rules: the warm off-white surface (`#FBF9F4`) is now a cool grey, and the type scale is no longer a notch above Material — it is a notch below. See §3 "Open conflicts". The reasoning that produced the originals is preserved here because it has not been refuted, only outvoted.

### Never colour alone, never text alone
Low-literacy users scan by shape and pictogram; colour-blind users can't rely on hue. Every option tile, status chip, and section header pairs **pictogram + text**; every status pairs **colour + icon + label**. Status colours are fixed law (M-UI-005): Pending **amber**, Synced **teal**, Needs-attention **red**, Approved **green**, Draft neutral.

### Leaving is always safe
Autosave on every answer (M-SYS-021). The exit dialog never threatens — it reassures: *"Your answers are saved. You can continue later."* Tool tiles show "Continue (step 4 of 9)". Fear of losing work is the #1 cause of field-app abandonment; we remove the fear, not just the risk.

### Offline is a fact, not a condition
No "you are offline" banners, spinners waiting for fetches, or greyed-out features (M-UI-006). Connectivity appears in exactly one place: the sync chip ("All data sent" / "3 waiting to send"). An empty picker is a sync problem to surface in Settings — never a loading state in a capture flow.

### Speak the user's language, plainly
Every string in both ARB files. Errors are task-language: *"Phone number needs 11 digits"* — never `ERR_VALIDATION_422`. Raw server reasons hide under a "details" affordance for supervisors.

## 2. Screen patterns

### Pattern A — Wizard (`WizardShell`)
For linear tools: **MOB-02 Screening** (9 steps), **MOB-10 Prioritization** (one need per step), stakeholder capture, tally end-of-day. Progress bar segments, step title as the question, per-step validation with an inline plain-language block message, Back never loses data, final review step with jump-edit, bottom Next/Submit.

### Pattern B — Section Hub + in-section wizard
For long tools: **MOB-04 Community Mapping** (7 sections), **MOB-09 Needs Assessment** (A–H). A hub screen lists sections as big pictogram cards with completion ticks and "n missing" chips; tapping a section enters a *mini-wizard* that pages that section's questions one per screen.

Why the hybrid (and not one 60-step wizard): field interviews are **non-linear** — the informant answers what they know now; the worker returns to gaps later. The hub gives random access and visible progress; the in-section wizard keeps the one-decision-per-screen feel. Submit lives on the hub, enabled only when required fields pass (M-UI-003).

### Pattern C — Add-card (repeatable groups)
Structures, influencers, resources, attendees, household problem rows: an empty state with illustration + add CTA, then cards (summary line + edit on tap + swipe-delete with confirm). Counting badge where totals matter (attendance).

### Pattern D — Counter capture (`CounterStepper`)
REP-07 tally replaces the paper 1–100 grid: one household per card, two 72 dp steppers (under-5 / immunized, max-clamped to under-5), haptic tick per press, swipe to advance with auto-numbering, persistent running-totals bar. Cross-check violations block at the control, not at submit.

## 3. Tokens

Generated from the Figma library **SMART CoMM-R — Mobile** (`lkRHzTr9wvHJCnpn4RTUuG`), collection "SMART CoMM-R". That collection has a single mode, *Light* — the design has no dark theme either, which matches §1. Source of truth in code: `lib/core/theme/app_colors.dart`, `app_spacing.dart`, `app_text_styles.dart`.

| Token | Value | Figma variable |
|---|---|---|
| Primary / accent | `#1C7293` | `text/accent`, `brand/teal` |
| Primary dark | `#065A82` | `brand/blue` |
| Primary container | `#DCF0F6` on `#0F5A73` | `status/synced-bg` / `-fg` |
| Secondary | `#92600C` on `#FDF0D5` | `status/pending-fg` / `-bg` |
| Canvas / card / dim | `#EEF1F4` · `#FFFFFF` · `#E6EAEF` | `bg/canvas`, `bg/surface`, `bg/surface-3` |
| Border default / strong | `#E2E5EA` / `#CFD4DD` | `border/default`, `border/strong` |
| Ink / muted / faint | `#1A1D2B` · `#565D70` · `#8B91A2` | `text/primary` `/secondary` `/tertiary` |
| Status pending | `#92600C` on `#FDF0D5`, dot `#D9932A` | amber (M-UI-005) |
| Status synced | `#21295C` on `#E3E7F5`, dot `#3B4A9E` | **navy — deviates from the Figma, see below** |
| Status attention | `#A52C22` on `#FBE4E1`, dot `#C1362B` | red |
| Status approved | `#226B41` on `#DCF2E5`, dot `#2F7D4F` | green |
| Status draft | `#4A5162` on `#EAEDF1`, dot `#8B91A2` | `status/neutral-*` |
| Brand navy | `#21295C` | `brand/navy` — **also in `android/.../brand_colors.xml`** |
| Touch min / primary / control / tile | 48 · 56 · 52 · 64 dp | `size/*` |
| Radius field / card / button / sheet / chip | 12 · 13 · 14 · 16 · pill | `radius/*` |
| Stroke hairline / field / selected / icon | 1 · 1.5 · 2 · 1.7 | `stroke/*` |
| Screen gutter | 16 (shell) · 22 (entry, wizard) | `space/screen-x` |
| Type scale | question 23 · screen-title 20 · section-title 16 · button 16 · field 15 · body 14 · label 12 · nav 10 | 30 named styles |

**Fonts.** **Inter** (variable, `wght` axis) for everything, **JetBrains Mono** (variable) for three numeric styles — `mono`, `mono-strong`, `stepper-value`. ~1 MB of APK between them, both SIL OFL 1.1, neither with a Reserved Font Name (so subsetting later is permitted without renaming). Numerals: Western Arabic, tabular figures in counters.

> **JetBrains Mono has no Hausa.** It maps none of ɓ ɗ ƙ Ɓ Ɗ Ƙ. It is for digits, codes and identifiers only — never a localized string, which would render as tofu in `ha` while looking perfect in `en`. Two gates enforce this: `tool/hausa_glyph_audit.py` (the font must cover its declared role) and `test/core/mono_usage_test.dart` (no file outside an allowlist may name a mono style). Inter was audited and covers every Hausa letter.

### Open conflicts with §1

The revamp took the Figma's values where they disagreed with the rules above, and these four are recorded rather than resolved — each reverses a decision made from field conditions, not taste:

1. **Canvas is cool grey, not warm off-white.** §1's anti-glare choice. Needs the sunlight test in §6.
2. **Type is ~30% smaller** — body 16 → 14, labels 14 → 12, smallest styles 10 and 8. §1 sized the old scale one notch *above* Material on purpose.
3. **Touch floors drop** from 56/64/72 to 48/56/52. Still clears M-SYS-041's 48 dp, but "≥ 56 dp if used mid-walk" no longer holds.

### Resolved: the teal collision

The Figma gives `#1C7293` three jobs at once — `brand/teal`, `text/accent` and `status/synced-dot`. Taken literally, the "sent" colour would appear on every screen as ordinary accent work, and a colour that is everywhere cannot also mean one specific thing.

**Resolution: the accent keeps the teal; synced moved to navy.** This is the one place the app deliberately deviates from the Figma, and it protects M-UI-005 rather than weakening it.

Navy was chosen by measurement. Against the teal accent it sits at ΔE 42 (CIE76); the nearest alternatives — a vivid blue and a slate-blue — managed only 21 and 26. It is also the only candidate with no confusable neighbour among the colours a sync chip can share a screen with, which matters because the stakeholder list renders quadrant chips and a `SyncStatusChip` together (`stakeholders_screen.dart`), and both blue and indigo candidates collided with `quadrantKey`. Contrast is 11.1:1 for the label on its own tint, 6.4:1 for the dot.

The pale chip *backgrounds* remain close to one another — six tints share a narrow lightness band and cannot all be separated. That is tolerable precisely because of §1: the icon and the label carry the meaning, and the tint only groups it.

## 4. Component inventory (`lib/core/widgets/`)

| Component | Use for | Never for |
|---|---|---|
| `BigPrimaryButton` + `BottomActionBar` | the screen's single primary action | more than one per screen |
| `ChoiceTile` | enum/multi-enum options (≤ ~7 visible), language picker | binary questions (use segmented) |
| `BigSegmented` | 2–3 exclusive answers: Yes/No, High/Low, Done/Not-done/N-A | 4+ options |
| `CounterStepper` | tally counts, any rapid numeric capture in motion | precise large numbers (use numeric keypad field) |
| `WizardShell` | linear flows and in-section paging | — |
| `SyncStatusChip` | every submission status, everywhere | ad-hoc status styling |
| `Pictogram` | tool tiles, section headers, empty states | decorative use without meaning |
| `EmptyState` | first-use and no-data screens | error states (errors get their own treatment) |

Dropdowns are a last resort: only for long reference lists (LGA, ward, settlement), always searchable, always offline-complete from ref tables.

## 5. Bilingual rules

- Every user-facing string in `app_en.arb` **and** `app_ha.arb` — a missing Hausa key fails review.
- Option labels come from reference data (`label_en`/`label_ha`, per-label fallback to English).
- Hausa can run ~20% longer: buttons and tiles must survive two lines; test both locales on every new screen.
- Voice-help references in form schemas map to per-field audio (`.ogg`) — the affordance ships in Phase 11.

## 6. Accessibility checklist (per screen, pre-merge)

- [ ] All targets ≥ 48 dp (≥ 56 dp if used mid-walk); no target touches a screen edge closer than 4 dp.
- [ ] Contrast ≥ 4.5:1 body, ≥ 3:1 large text — verify on the warm surface, not white.
- [ ] Meaning never carried by colour alone; selected states have shape change (border/check/fill).
- [ ] Semantics labels on custom controls (steppers announce label + value).
- [ ] Both locales render without truncation; dynamic type +1 step doesn't break layout.
- [ ] One-handed walkthrough: complete the flow with the right thumb only, phone in hand.
- [ ] Sunlight test (or max-brightness + 50% grey overlay simulation): everything still legible.
