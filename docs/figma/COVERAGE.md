# Figma coverage audit — what the revamp was actually built against

Written after the section-hub miss, where the hub's rows were restyled through
the general token pass and shipped with a chevron, while the design specifies a
numbered badge that becomes a tick plus an accent border on the next unfinished
section. That was not a judgement call; it was a frame nobody opened.

This audit exists to say precisely which parts of the revamp were built by
reading the design and which were built by applying tokens and hoping. **The
distinction is not visible in the diff**, and every file in the branch looks
equally finished.

File key `lkRHzTr9wvHJCnpn4RTUuG`. Four pages, 81 screens, ~45 component sets.

---

## Summary

| | read in detail | total | |
|---|---|---|---|
| `00 Foundations` components | ~30 | ~45 | good |
| `01 Entry` screens | 0 (structure only) | 7 | **composition unread** |
| `02 Field Worker` screens | 8 | 46 | **38 unread** |
| `03 Supervisor` screens | 0 | 28 | **all unread** |

**Screens read: 8 of 81.** The component library is well covered; the screens
are not. Everything below follows from that one fact.

This is not as bad as 8/81 sounds — the app is component-driven, and a screen
built from correctly-styled components is mostly correct by construction. It is
also not as good as the branch looks: what a screen *composes*, what it puts in
what order, and what state it shows are exactly the things components cannot
tell you, and exactly what the hub got wrong.

---

## What was read

**Components (`00 Foundations`)** — read properly, via `use_figma` dumps of
geometry, fills, strokes and text:

buttons (5 tones + action bar) · choice tile · segmented (default + tile) ·
stepper · field/text (default, filled, error) · field/picker (both states) ·
chip/autofill · chip/context · tool-tile (3 tones) · sync-banner · pin dot/key ·
wizard progress-dot, header, question · progress/row · state/empty · hero/icon ·
geo (3 accuracy states) · row/item

Plus the complete variable collection (74) and text styles (30), which is why
the token layer is trustworthy.

**Screens** — 8, all on `02 Field Worker`:

`01 Home` · `02 Capture grid` · `03 Communities` · `04 More` ·
`05/06 Section overview` (read late, after the miss) ·
`27 My Work · Drafts` · `30 My Work · Needs attention`

**`01 Entry`** — the page metadata was read, so the *instance composition* of all
seven screens is known (which components, in what order, at what size). Their
text, variant props and states were never read.

---

## What was not read, and what shipped anyway

Ordered by how much the screen's design differs from "a stack of standard
components", which is the same as ordering by risk.

### High — bespoke visuals restyled with no reference

| app file | design frames never opened |
|---|---|
| `problems/presentation/problem_tree_view.dart` | `44 choose core problem`, `45 add root causes`, **`46 tree visual (payoff)`** |
| `stakeholders/stakeholders_screen.dart`, `presentation/quadrant_card.dart` | `31–35 Stakeholder` (5 screens) |
| `needs/presentation/ranked_needs_view.dart` | `42 Prioritization`, `43 ranked result` |
| `capture/presentation/geo_point_field.dart` | `12/13/14 S4 GPS` — the `geo` **component** was read, the screens were not |

The problem tree is the clearest exposure: the library contains `tree/node`
(6 variants) and `tree/connector`, neither of which was opened, and the tree is
hand-drawn with `Container`s. Same for `quadrant/card` (4 variants) and
`prio/rank-row` (2) — components that exist, were never read, and whose app
counterparts were restyled from tokens alone.

### Medium — standard components, unverified composition

| app file | frames never opened |
|---|---|
| `core/widgets/wizard_shell.dart` | `18 S6 Priority needs`, `19 Review before submit`, and all of `03 Supervisor / 07–20` (S1–S9 + review) |
| `capture/presentation/field_view.dart` | `08–11`, `39–41` — every field-level screen |
| `monitoring/.../supervision_report_screen.dart`, `attendance_sheet_screen.dart` | no frames exist for these at all |
| `tracker/.../my_activities_screen.dart` | none exist |
| `schedule/schedule_screen.dart` | `26 My Schedule` (supervisor page); `schedule/day-card` component unread |
| `settings/*` (5 screens) | `27 Organization`, `28 Settings`; `settings/row`, `org/section-row` unread |
| `my_work_screen.dart` | `28 Pending`, `29 Synced (queue clear)` — 2 of 4 states read |

### The whole supervisor surface

All 28 frames unopened, including `toggle/scope` (mine|team), `chip/worker`,
`avatar/initials`, `row/subject`, and the nine-step MOB-02 screening flow with
its validation states. The scope toggle was already recorded as the one real
backend extension the design implies; the rest were simply never looked at.

### Screens the design has and the app does not

`06 Create new mobilizer`, `04/05 Subject select`, `21 Submitted (Pending)`,
`17 S5 Add sheet`, `26 delete confirm`. Not regressions — but they are design
intent nobody has costed.

---

## What this means

1. **The token layer and the component kit are sound.** They were built from
   dumps of the real thing, and the hardware walk confirmed them.
2. **Composition was assumed.** Where a screen is a list of standard rows, that
   assumption mostly held. Where a screen is a bespoke visual — tree, quadrant,
   ranked list, GPS card — there is no reason to believe it holds, and one
   confirmed case (the hub) where it did not.
3. **The failure is silent.** A screen restyled from tokens compiles, passes
   every test, renders tidily, and looks finished. Nothing distinguishes it from
   one built against its frame. That is why this file exists rather than a
   mental note.

## Closing it — status

Worked in the order above.

| | frames read | outcome |
|---|---|---|
| 1. Problem tree | `46`, `tree/node` ×3, `tree/connector` | **done** — connector is an arrow, core problem solid navy, effect/cause tones split |
| 2. Stakeholder quadrants | `quadrant/card` ×4 | **done** — form adopted, colours refused (see below) |
| 3. Prioritization | `prio/rank-row` ×2, `deficit-bar` ×2 | **done** — rank badge squared off; deficit bar moved off the pending amber |
| 4. GPS | `geo` ×3 | **partial** — readout done, **map deliberately not built** |
| 5. Supervisor | `08 S1 invalid phone`, `20 Review` | **sampled** — composition confirmed; review screen rebuilt |
| 6. `01 Entry` props | — | **outstanding** |

All five closed items were then confirmed on an Infinix X6837: the hub's badges,
ticks and next-section border; the quadrant card in the app's indigo rather than
the design's green; the geo readout; the picker plates tinting only when they
hold a value. One further defect surfaced during that walk and is fixed — see
`PickerRow.icon`.

### The pattern the audit turned up

Three of the four bespoke screens disagreed with the design **on colour, in the
same way**: it reuses its small palette freely, painting quadrants, GPS accuracy
and tree effects in the four status families. This app spent three phases
learning it cannot do that, and `status_palette_test` exists because of it.

So the rule applied throughout: **form from the design, colour from the rule
that predates it.** Each deviation is recorded at its call site.

The prioritization bar was the sharpest instance, because the collision was
*created by the revamp*: collapsing `secondary` onto the design's single amber
made a deficit bar the exact colour of "waiting to send", under a comment that
already explained at length why it must not be. The borrowing arrived through
the palette rather than through a call site, which is a route the grep-based
test cannot see.

### Still open

* **The GPS map.** `geo` draws a rendered map with a pin. The app has no map
  dependency, no tile source and no offline tile store, and a field app whose
  premise is working without signal cannot show a map that needs one. Building
  it means a package, a licence-audit pass, tiles inside the 500 MB media budget
  (M-SYS-031), and a decision about what to draw when tiles are not cached.
* **`01 Entry` text and variant props** — composition is built and verified on
  hardware; the exact strings and states were never read.
* **26 of 28 supervisor frames.** The two sampled confirmed that the flow is
  standard components, so the risk is now low, but `04/05 Subject select`,
  `06 Create new mobilizer` and the `toggle/scope` screens describe behaviour
  the app does not have — design intent nobody has costed.
* **Screens with no frames at all**: supervision report, attendance sheet, my
  activities. Restyled from tokens because there is nothing else to build
  against.
