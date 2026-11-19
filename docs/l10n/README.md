# Hausa review checkpoint — Phase 6 (2026-07-28)

BUILD_PLAN task 6.6. The point of doing this now rather than at Phase 12: the
reusable strings (navigation, status chips, validation, the capture shells)
stabilized with Phase 6, Hausa runs roughly 20% longer than English, and a
layout break found here costs an afternoon where the same break found in
hardening costs a rework of every screen that inherited it.

## What this checkpoint is, and what it is not

It is a **mechanical pass plus an automated gate**:

* every user-visible string is collected into one reviewable packet,
* the app is rendered end to end in Hausa on the narrowest handset in the
  fleet, and any layout overflow fails the build.

It is **not** a native review. Whether *A Lura da Su* is what a mobilizer in
Kano would actually say is a question only a first-language speaker can
answer, and none has seen these strings yet. Every Hausa string in the app is
therefore **unverified**, including the ones added by this phase. The packet
below is what a reviewer needs; the sign-off is still outstanding and stays
outstanding until someone's name is on it.

## The packet

```bash
python3 tool/l10n/review_packet.py     # writes docs/l10n/hausa_review.csv
```

One row per string: where it comes from, the English, the current Hausa, an
empty `hausa_reviewed` column, and a note flagging anything suspicious
(missing, identical to English, or long enough to threaten a layout). Both
the packet and whatever comes back belong in git, so the review is a fact in
the history rather than an email.

## What it found

Four things, two of them fixed in this phase and two of them content gaps
that belong to the backend.

### 1. Dates threw in Hausa — *fixed*

`intl` 0.20 ships date symbols for no `ha` locale (its only `ha*` entry is
`haw`, Hawaiian), and `DateFormat` does not fall back for an unknown tag — it
raises `ArgumentError: Invalid locale "ha"`. So **community detail, the
wizard's review step, and every `date` field in every tool crashed during
build with the app in Hausa.** Nothing had caught it because nothing had ever
rendered a date in Hausa on purpose.

Hausa dates are now composed by `core/utils/app_dates.dart` from month names
in the ARB — reviewable like every other string, and in the packet. English
keeps `intl`. Pinned by a test in `test/widgets/hausa_layout_test.dart`.

### 2. `SyncStatusChip` overflowed by 62 px — *fixed*

"Sent" is *An aika*, 175% of the English. The chip's label had no flex, so it
ran off the side of a community card at 360 dp. Now `Flexible`. This chip is
on every card in the app, so the fix is worth more than the one screen that
exposed it.

### 3. Every option label is English — *backend content gap*

**283 of 283** option-list items have no `label_ha`, in the mobile seed and in
the backend fixture it is generated from
(`modules/refdata/fixtures/commr_option_lists_seed.json`). The plumbing is
complete on both sides — `SeedLoader` and `PullService` both read `label_ha`,
`OptionCatalog` falls back to English per item — so this is missing **data**,
not missing code. Until it is filled, a Hausa-speaking worker reads Hausa
prose and taps English choices.

Fixing it is a backend change: add `label_ha` to the fixture (item `code`
values must not move — submissions store codes), re-run `seed_option_lists`,
and the labels reach handsets over `/sync/reference` with no app release.

### 4. Every field label is English — *backend content gap*

All **302** `label` / `help` / `title` strings across the 13 published
rendering documents carry `"ha": ""`. `Bilingual.resolve` falls back to
English per string, so nothing breaks, but a form in Hausa is a Hausa shell
around English questions. Same shape of fix as (3), in
`forms_engine/render_blocks.py`, delivered over `/sync/schemas`.

Together, (3) and (4) mean **Hausa is presently a partial experience**: the
app's own chrome is translated, the content is not. That is the single
largest outstanding item for M-SYS-040 and it is not a mobile change.

## The automated gate

`test/widgets/hausa_layout_test.dart` runs in CI. It boots the real app in
Hausa at 360 × 640 logical pixels — an Infinix Smart / Tecno Spark at its
narrowest — walks the shell tabs and every screen the build has, and fails on
a `RenderFlex` overflow.

Its limit, worth remembering before trusting a green run: **widget tests
measure text with a test font, not the device's.** A 5.8 px clip in Phase 3B
was invisible to the suite and obvious in an attached `flutter run`. The gate
catches the 62-px class of break, not the 6-px one. Real-device Hausa passes
stay in `docs/TESTING_GUIDE.md`.

---

## Phase 12.3 — the release gate, and where it stands (2026-08-04)

BUILD_PLAN task 12.3 is *"Native Hausa review of all strings + option labels
(release gate)"*. **It is not met, and no amount of work inside this repository
can meet it.** Recording the state precisely, because "outstanding" has been
true since Phase 6 and the shape of what is outstanding has changed.

The packet is refreshed against the current build:

```bash
python3 tool/l10n/review_packet.py     # docs/l10n/hausa_review.csv
```

**718 rows**, up from 572 at Phase 6:

| | count | state |
|---|---|---|
| App strings (ARB) | 435 | Hausa present for all 435; **31 flagged** as suspicious (missing, identical to English, or long enough to threaten a layout) |
| Option labels (refdata) | 283 | **0 have Hausa. All 283 missing.** |
| Document label/help/title | 302 | all `"ha": ""` — see item (4) above |

So the gate has two halves and they need different people:

1. **The 435 app strings need a reviewer.** They exist, they render, and *not one
   has been read by a first-language speaker* — including every string added
   since Phase 6 and the plaintext advisory added in 12.5. A worker who
   half-understands a security warning is not warned. This is a person-shaped
   task: hand `hausa_review.csv` to a Hausa speaker who has seen the app, fill
   the `hausa_reviewed` column, and commit what comes back so the review is a
   fact in the history rather than an email.
2. **The 585 content strings (283 + 302) are backend data, not mobile code.**
   The plumbing on both sides already reads `label_ha` / `ha`. Filling the
   backend fixture and `forms_engine/render_blocks.py` reaches every handset
   over `/sync/reference` and `/sync/schemas` **with no app release**. Nothing
   mobile can do brings this forward.

### Why Phase 12 closes with this open

Salim's call, 2026-08-03. Blocking the phase would stop seven other tasks on a
dependency that is a person's calendar, and the gate is a **release** gate rather
than a phase gate — the distinction matters because everything else in Phase 12
is what makes a release *possible*, and this is what makes one *responsible*.

**It stays a release blocker.** A pilot that puts this app in front of Hausa-first
mobilizers before item (1) is done is running an untested interface, and
`docs/PILOT_CHECKLIST.md` lists it as a gate for exactly that reason.
