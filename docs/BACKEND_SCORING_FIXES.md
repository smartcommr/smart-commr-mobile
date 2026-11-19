# Backend fix plan — defects mobile found in the shared contracts

**D1–D5 raised from mobile Phase 7 (2026-07-29/30); D6–D8 from Phase 8
(2026-07-31). Owner: the backend repo
(`~/Desktop/projects/personal/smart_comm-r`), not this one.**

Jump to the Phase 8 three: [D6](#d6), [D7](#d7), [D8](#d8). They are a different
tool set from D1–D5 but the same three shapes — a published document that
disagrees with its own field contract, a vocabulary written down twice, and a
failure that logs instead of telling anyone.

Building MOB-09/MOB-10 against the published documents turned up **five** places
where the backend disagreed with itself. **All five are fixed (2026-07-30).**
The write-ups are kept rather than deleted — each says what the defect
was, how it was found, and what the fix turned out to be, which is usually not
quite what was first proposed.

Original framing follows.

It turned up five places where the backend disagrees with itself: the scoring engine's constants, the
published option lists, the render blocks, and the identifier MOB-10's link is
resolved by. None was found by reading the code — each has a command below you
can re-run, and D4 is confirmed against a real offline-captured chain.

Mobile ships **faithful copies** of the backend's rules in every case, so the
device and the server agree (the golden corpus in `test/golden/needs_scoring/`
passes byte-for-byte). So none of these were mobile bugs, and the app needed no
release for any of the fixes to land: D1 travelled to handsets in the reference
stream, D2 in the schema stream, D3 and D4 were server-side. What they cost while
open was **the correctness of the numbers workers and reviewers see** — in D2's
case a `score_mismatch` flag on almost every healthy assessment, and in D4's case
every mobile prioritization stored detached from its source.

**All five are fixed (2026-07-30):** ~~D5~~, ~~D4~~, ~~D3~~, ~~D2~~, ~~D1~~.

Two things are deliberately still open and are decisions rather than defects:

* **`spring`** — should an undifferentiated spring count as an improved water
  source? Needs the option list split into protected/unprotected first (D1).
* **MOB-10 rankings are never compared.** The server recomputes and stores its own
  without checking the device's, so a divergence in that rule stays invisible in
  production — which matters more now that the ranking actually depends on the
  assessment (D4). MOB-09 scores *are* compared (`score_mismatch`).

One more from the same investigation, fixed but worth remembering: re-seeding
projects in a live instance mints new ids and silently invalidates every device's
stored project choice (D5's root cause). Stable ids or a migration.

---

## D2 — `school_status` is published as a single select but scored as a list ✅ FIXED

**Was the highest-severity of the five**, being the only one that made device and
server disagree on a number and so the only one to break M-NFR-007.

Both SRDs specify `school_status` as **multi-enum**
(`docs/srd/srd_mobile.md`, `docs/srd/srd_web.md`: *"Multi: Functional,
Partially Functional, Non-Functional, Closed Temporarily, …"*), and
`scoring._school_status` reads it as a list — the share of selected statuses
that are non-functional. But the render block publishes it as `select_one`:

```
modules/forms_engine/render_blocks.py:347
    _f("school_status", "select_one", "School status",
       appearance="dropdown", options=_ol("school_status")),
```

So a device stores one code, a string. Iterating a Python string yields
characters, none of which are in `SCHOOL_FUNCTIONAL_STATUSES`, so the share is
always `len/len == 1.0`:

```console
$ python3 -c "
import sys; sys.path.insert(0,'.')
from modules.mobilization import scoring
for v in ['functional','non_functional','partially_functional']:
    print(v, scoring.score({'school_status': v})['normalized']['education'])
print('as a list', scoring.score({'school_status': ['functional']})['normalized']['education'])
"
functional 0.25
non_functional 0.25
partially_functional 0.25
as a list 0.0
```

A community whose schools are all working scores the same education deficit as
one whose schools have closed.

### Fixed 2026-07-30 — backend commit `6436c15`, corpus re-vendored here

Both halves of the proposal landed, and the second turned out to be load-bearing
rather than the "optional belt-and-braces" it is called below:

```
              before   after
functional     0.25     0.0
partially      0.25     0.0
non_functional 0.25     0.25
```

- `render_blocks` publishes `select_multi` + `tiles`. The golden fixture was
  **regenerated from `build_documents()`**, not hand-edited, so the two-line diff
  is exactly the widget change. `seed_form_schemas` reconciles v1 in place, so
  handsets pick it up over `/sync/schemas` with no version bump — and because the
  JSON Schema constrains `sections` only as an object, a string and a list both
  validate and nothing in flight is at risk.
- `scoring._codes()` tolerates a bare string. Not optional: every assessment
  already stored holds one, so any later rescoring must read it correctly, and a
  handset that has not pulled the new document yet still sends one.

**Not backfilled.** Stored `normalized`/`sector_scores` keep the old education
figure until something rescores them; re-approval does. Silently rewriting
authoritative numbers a reviewer may have acted on is a person's call, not a
migration's — the same judgement as `0009_relink_detached_prioritizations`.

Mobile needed no code change (its scorer already coerced, which is *why* the two
disagreed), but the corpus is re-vendored and a group of tests now pins the
agreement on both shapes — `test/core/needs_scoring_conformance_test.dart`,
"school_status, the one field that made the two platforms disagree".

<details>
<summary>The fix as originally proposed here</summary>

1. `modules/forms_engine/render_blocks.py:347` — `select_one` → `select_multi`,
   `appearance="dropdown"` → `appearance="tiles"` (nine statuses; tiles is what
   the other multi-selects in this document use).
2. Republish: `./manage.py seed_form_schemas` (bumps `mob09_needs` to v2).
3. Re-vendor the rendering corpus so the web preview and the app agree:
   `bash tool/sync_rendering_corpus.sh` **in the mobile repo**, then
   `flutter test test/core/rendering_conformance_test.dart`.
4. Optional belt-and-braces in `scoring._school_status`: treat a bare string as
   a one-element list, so a document that regresses cannot silently produce
   1.0 again. Mobile already does this (`_Rules._codes`).

</details>

Confirmed after the fix: the renderer is document-driven, so `select_multi`
became tiles with no mobile code change at all.

---

## D1 — `IMPROVED_WATER_SOURCES` uses codes the option list never emits ✅ FIXED

**No device/server divergence** — mobile copied the constant verbatim — but the
WASH deficit was inflated for any community on piped, sachet or bottled water.

```
modules/mobilization/scoring.py:41
    IMPROVED_WATER_SOURCES = frozenset({"piped", "borehole", "protected_well",
                                        "rainwater", "sachet", "bottled"})
```

The published `water_sources` list emits `piped_water`, `sachet_water`,
`bottled_water` (`modules/refdata/fixtures/commr_option_lists_seed.json`), so
three of the six never match. Only `borehole`, `protected_well` and `rainwater`
can ever count as improved:

```console
$ python3 -c "
import sys; sys.path.insert(0,'.')
from modules.mobilization import scoring
r = scoring.score({'water_sources': ['piped_water'], 'safe_water_available': 'yes'})
print('wash', r['sector_scores']['wash'], '/', r['max_possible']['wash'])
"
wash 2.0 / 10.0
```

The SRD names these in prose ("piped/borehole/protected well/rainwater/sachet/
bottled", `docs/srd/srd_web.md:1019`), so the codes were transcribed from the
prose rather than from the refdata.

### Fixed 2026-07-30 — backend commit `696b406`, mobile alongside

```
piped_water    1.0 -> 0.0
sachet_water   1.0 -> 0.0
bottled_water  1.0 -> 0.0
spring         1.0 -> 1.0   (deliberately)
```

**Step 2 below was wrong: no new weight-set version is needed.**
`WeightSetService.reference_payload()` computes `scoring_constants()` fresh and
attaches it to *every* weight-set row, so the constants are **structural and
unversioned** — as `scoring.py`'s own docstring says ("the weight-set only tunes
the numeric weights"). The correction reaches handsets on the next
`/sync/reference` pull with no bump and no app release; verified on docker-dev,
where v1 now ships the six published codes.

Worth naming the trade-off that follows: because constants are not versioned,
rescoring an old assessment applies *today's* constants rather than the ones it
was scored under. That is the intended design, but a constant correction does
silently change what a rescore produces.

**`spring` stays out, and stays a question.** The JMP ladder counts a *protected*
spring as improved; the published list offers one undifferentiated `spring`, so
counting it would credit unprotected springs too. Matching the SRD's six exactly
is the honest default — splitting the option list is the precondition for changing
it. Mobile agrees, and its reference-stream test now uses `spring` to demonstrate
what a future correction would look like.

**The corpus blind spot is closed.** `04_published_codes.json` uses only codes the
published lists actually emit; it fails under the old constant, where all three
original fixtures pass either way (`02_best_case` uses `['piped', 'borehole']` —
`borehole` carried it and `piped` was always dead weight). It pins D2's
`school_status` multi-select in the same breath.

Two tests on each side had **pinned the defect in place** and were rewritten:
`test_scoring_constants_shape` asserted `"piped" in improved_water_sources`, and
mobile's *"corrected constants arrive from the reference stream"* used the broken
v1 list as its setup. A test holds a bug as easily as it holds a fix.

<details>
<summary>The fix as originally proposed here</summary>

1. `scoring.py:41` — align to the published codes:
   `{"piped_water", "borehole", "protected_well", "rainwater", "sachet_water", "bottled_water"}`.
   Consider whether `spring` belongs (a protected spring is an improved source
   under the JMP ladder; the published list does not distinguish protected from
   unprotected springs, so leaving it out is defensible — but it should be a
   decision, not an omission).
2. **Publish a new weight-set version.** The constants ride along with the
   weights in `WeightSetService.reference_payload`, so a new version is how the
   correction reaches handsets — with no app release. Existing assessments keep
   their old version and their old numbers, which is the point of versioning.
3. Add a fixture to `modules/mobilization/tests/golden/needs_scoring/` using
   **published** codes. Every current fixture uses codes the option lists cannot
   produce (`piped`, `sachet`, `vendor`, `surface`), which is exactly why the
   corpus did not catch this. Then re-vendor in mobile:
   `bash tool/sync_needs_scoring_corpus.sh`.

</details>

---

## D3 — `priority_sectors` says `livelihoods`, the scoring sectors say `livelihood` ✅ FIXED

**Filed as "low impact" and that was wrong the moment D4 landed.** While every
prioritization was stored detached from its assessment, `sector_normalized` was
`{}` and *every* sector scored 0.0 — so this spelling could not be seen to matter.
Fixing the link made it live.

`scoring.SECTORS` and `DEFAULT_WEIGHTS` use `livelihood`; MOB-09's
`identified_needs` group uses `livelihood`; but the `priority_sectors` option
list — which MOB-10's `sector` field is bound to
(`render_blocks.py:407`) — emits `livelihoods`, plus `others`, which is not a
sector at all.

`NeedPrioritizationService.rank` looks the sector up in the assessment's
`normalized` map:

```python
"sector_score": sector_normalized.get(item.get("sector"), 0.0)
```

so a livelihood need always contributes `0.0` to the tie-break, however deficient
that sector was. Two needs tied on score and impact then fall through to capture
order instead of to the assessment's own judgement.

### Fixed 2026-07-30 — backend commit `ba71b27`, mobile alongside

Option **(b)**, and for a reason that only became clear on closer reading: **both
spellings legitimately occur in one payload set.** A device seeds an item's
`sector` from the assessment's own ranking, which is canonical (`livelihood`); a
worker picking from the dropdown by hand gets the published code
(`livelihoods`). So renaming the option code would not have been sufficient even
before counting the migration cost — the ranker has to handle both regardless.

`scoring.canonical_sector()` aliases `livelihoods → livelihood` and returns None
for anything outside `SECTORS`. Mobile mirrors it as `canonicalSector` in
`lib/core/services/scoring_service.dart`, because the server still does not
compare MOB-10 rankings and a divergence here would be invisible in production.

**A second half of the bug surfaced while fixing it.** `priority_sectors` carries
an `others` escape and `allows_other_text`, so a captured "sector" need not be one
— and the bare lookup let `others` **borrow** any deficit keyed under the same
word. The canonical check closes that too; the test for it fails with
`assert 0.5 == 0.0`.

The captured code is left exactly as the worker chose it. This is a lookup, not a
rewrite.

<details>
<summary>The two options originally weighed here</summary>

* **(a) Align the option list** — rename the item code to `livelihood`. Cleanest,
  but it is a **published code change**: existing `NeedPrioritization.items`
  rows and any captured MOB-10 payload hold `livelihoods`, so it needs a data
  migration, and mobile handsets hold the old code in refdata until they sync.
* **(b) Map in the ranker** (recommended) — normalise the sector key inside
  `rank()` before the lookup (`livelihoods` → `livelihood`, `others` → no
  sector). No published-code change, no migration, and it also handles `others`,
  which has no deficit to look up under any spelling.

Whichever is chosen, mobile must match it, because there is a second and larger
problem here:

> **The server never compares MOB-10 rankings with the device's.**
> `materialize_prioritization` recomputes the ranking and stores its own result
> without checking ours — unlike MOB-09, which flags a mismatch. So a divergence
> in this rule is **invisible in production**: the worker submits the order they
> saw on screen and the record quietly holds a different one.

That asymmetry is worth fixing on its own terms. Two options, in increasing
order of effort: log a warning when the device sent an order that differs, or
store a `rank_mismatch` flag beside the items as MOB-09 does. Mobile does not
currently send its computed ranking at all (the document has no property for
it), so this would need a payload addition — worth doing only alongside the
flag, not before.

</details>

---

## D4 — a mobile MOB-10 can never link to its MOB-09 assessment ✅ FIXED

**Found 2026-07-29 while verifying the offline chain on device. Arguably the most
consequential of the four**, because it silently detaches every
mobile-captured prioritization from the assessment it prioritizes, and nothing
anywhere reports it.

`materialize_prioritization` resolves the link like this:

```python
# modules/mobilization/services.py
assessment = NeedsAssessment.objects.filter(id=payload.get("assessment")).first() \
    if payload.get("assessment") else None
sector_normalized = assessment.normalized if assessment else {}
```

It matches on **`NeedsAssessment.id`** — a value the device has no way to know.
A phone has three candidate identifiers for the assessment it captured, and none
of them is that one:

```console
$ ./manage.py shell -c "..."      # against a real mobile-captured chain
submission.client_uuid : e171ff5d-7843-472b-a246-a431f94e84db
submission.id          : 019f8689-9c56-7ce3-83f2-8bba76db2ac8
NeedsAssessment.id     : 019f8689-9c68-7012-a09b-ba30ee135899

what resolves in materialize_prioritization:
  submission.client_uuid     -> no match
  submission.id (server_id)  -> no match
  NeedsAssessment.id         -> RESOLVES
```

`NeedsAssessment` is created *by* materialization with its own primary key, and
no pull stream carries it to handsets. So:

- the prioritization is stored with `assessment = None`,
- `sector_normalized` is `{}`, so **every need's sector deficit reads 0.0** and
  MOB-10's third tie-break is silently dead (this subsumes D3 — fixing the
  `livelihoods`/`livelihood` spelling changes nothing while the map is empty),
- the web views cannot join a prioritization to its source assessment.

And it fails **quietly**: `payload.get("assessment")` is present and truthy, so
there is no "missing reference" branch to log. The record looks fine.

### Why the id_map does not solve it

The sync API returns `id_map` (client_uuid → Submission server_id) precisely so
cross-tool references can resolve (M-DATA-004), and mobile does consume it
(`PushService._applyIdMap`) — but it stores the server id on its own rows and
does not rewrite payload references. Even if it did, the third line of the
console output above is the point: the **Submission** server id does not resolve
either. This is not a remap mobile can perform.

### Fixed 2026-07-30 — backend commit `932f686`

`_resolve_assessment_ref()` accepts all three spellings, tries the assessment id
first so web behaviour is unchanged, logs an unresolvable reference instead of
swallowing it, and tolerates a non-UUID reference rather than taking the
reviewer's approval transaction down. Migration
`0009_relink_detached_prioritizations` repairs rows already stored detached — but
deliberately does **not** rewrite their stored `items`, because silently changing
a ranking a reviewer may have acted on is worse than leaving it for re-approval.

Verified against the real offline-captured chain from the handset:

```
payload.assessment : 019fb0f1-ea6e-...   (the MOB-09 submission's client_uuid)
its NeedsAssessment: 019fb0f7-3391       <- a different id: the whole bug
link resolved      : True
sector_score       : 0.375               (was 0.0)
```

**This makes D3 matter again.** While the link was always NULL every sector scored
0.0 and the `livelihoods`/`livelihood` spelling mismatch was invisible. Now that
sector scores are read, that one sector still reads 0.0 — a live defect rather
than a cosmetic one. D3 is next.

<details>
<summary>The fix as originally proposed here (essentially what landed)</summary>

Accept any of the three spellings, keeping web-created records working:

```python
ref = payload.get("assessment")
assessment = None
if ref:
    assessment = (
        NeedsAssessment.objects.filter(id=ref).first()                       # web
        or NeedsAssessment.objects.filter(source_submission__client_uuid=ref).first()
        or NeedsAssessment.objects.filter(source_submission_id=ref).first()
    )
if ref and assessment is None:
    logger.warning("Prioritization %s references unknown assessment %s", submission.id, ref)
```

The `client_uuid` branch is the one mobile needs. The warning matters as much as
the lookup: a reference that cannot be resolved should say so, or the next
version of this bug will be just as invisible.

Two things worth doing alongside it:

- **Backfill.** Every mobile prioritization already ingested is detached. A data
  migration can re-link them by walking `NeedPrioritization.source_submission`
  → its payload's `assessment` → the matching assessment.
- **Compare, as MOB-09 does.** The server recomputes the MOB-10 ranking and
  stores its own without ever checking the device's, so a divergence in the rank
  rule is invisible in production (noted under D3). Now that D4 is fixed the
  ranking actually depends on the assessment, which makes that comparison worth
  more, not less. **Still open.**

</details>

**Confirmed on live data 2026-07-30**, once the Phase 5 sync block was fixed and
a real offline-captured chain finally reached the server:

```
payload.assessment  = 019fb0ab-245f-7e41-be86-b8dff7070c4c   (the MOB-09 client_uuid)
materialized        = True
resolved assessment = None
ranked items        = [('The primary school has no roof', rank 1, score 5, sector_score 0.0)]
```

Mobile wrote the correct identifier; the server stored the prioritization
detached and scored its sector deficit as 0.0.

### What mobile does today

Sends the assessment's **client_uuid**, which is the only identifier it has for
an assessment that may never have been pushed — and being able to prioritize
such an assessment is the whole of FR-M-011's alternate flow. Verified on device
2026-07-29: the picker offers an assessment captured seconds earlier in airplane
mode and the payload carries its client_uuid. `tool/durability/needs_to_prioritization.sh`
asserts the server-side resolution and will keep failing until this lands.

---

## D5 — an unresolvable `project` reference is a 500, and it poisons the batch ✅ FIXED

**Found 2026-07-30 while closing the mobile sync defect, and it is the reason
that defect existed at all.** Not a scoring bug, but it belongs with these
because it is the same shape: the server is strict about an identifier the device
cannot verify, and fails in the mode that hurts most.

A device pushed a submission whose `project` was a project that had been
**recreated** server-side (same name, new id). The server does not check the
reference — it inserts and lets Postgres object:

```
psycopg2.errors.ForeignKeyViolation: insert or update on table
  "workflow_submission" violates foreign key constraint
  "workflow_submission_project_id_..._fk_projects_project_id"
DETAIL: Key (project_id)=(019fb036-ef00-7cd2-bd68-69244304d33d)
        is not present in table "projects_project".
django.db.utils.IntegrityError: ...
→ HTTP 500
```

Two things make this severe rather than untidy:

1. **A 500 is a transport failure by contract**, so the device is entitled — and
   designed — to retry the identical bytes forever. A reference that will never
   resolve therefore becomes a permanent retry. What the device needs is a
   per-record `rejected` with a reason, which is the vocabulary §7.4 already
   defines and which My Work already renders.
2. **`push_batch` wraps the whole batch in one `transaction.atomic()`**, so one
   such record takes the **entire batch** down with it — up to 200 perfectly good
   captures from other tools, rejected together, with no per-record results at
   all. Combined with (1), one stale reference could stop a handset syncing
   indefinitely. It did: thirteen attempts, two innocent captures stranded behind
   it, and from the outside it looked exactly like "sync is broken".

Mobile now survives this (a batch the server keeps 500-ing is surfaced after
`maxServerRejectRetries` and the queue moves on), but surviving a 500 is not the
same as being told what is wrong: the worker sees "This could not be sent" where
they could have been told the project no longer exists.

### Fixed 2026-07-30 — backend commit `604ac46`

Not by validating up front, which is what this note originally proposed: the
savepoint and the `except IntegrityError` were **already there**, and
`common/db.py::assert_constraints()` was already written for exactly this class
of bug. `create_submission` simply never called it, so on Postgres the deferred
constraint was checked at the outer COMMIT and neither the savepoint nor the
handler ever saw it. One line, inside the record's savepoint.

The rejection now carries a plain-language reason plus an `UNKNOWN_REFERENCE`
code in `errors[]`. Verified against docker-dev with the real orphan id from the
production traceback: batch succeeds, the good record is accepted and committed,
the orphan is rejected and is not. Pinned by two tests in
`syncapi/tests/test_batch_mixed.py` that fail without it.

The phase-06 notes had claimed "a bad-FK record rolls back only itself" — false
in practice, and corrected in place there rather than appended to.

**Still open at the source:** the reference was dangling because a project had
been *recreated* server-side under a new id, which also silently invalidates
every device's stored project choice. Re-seeding projects in a live instance
needs stable ids or a migration.

<details>
<summary>The fix originally proposed here (superseded)</summary>

Validate the references before the insert and return a per-record rejection:

```python
# WorkflowService.create_submission, before saving
if data.get("project") and not Project.objects.filter(id=data["project"]).exists():
    return {"success": False, "error_code": "UNKNOWN_PROJECT",
            "message": "This project no longer exists on the server.",
            "errors": [{"code": "UNKNOWN_PROJECT", "path": "project", ...}]}
```

…and the same for `community`. Then either give each record its own savepoint so
one rejection cannot roll back its batch-mates, or validate every record up front
and reject only the offenders. A 500 from `/sync/batch` should mean "the server
broke", never "your data referenced something".

</details>

### Worth fixing at the source too (still open)

A project recreated with a new id also silently invalidates every device's stored
choice — the mobile chip reads "No project selected" for a worker who had
selected one, and captures made before anyone notices are mis-stamped. If
projects are ever re-seeded in a live instance, they need stable ids or a
migration. Mobile now clears the dangling choice and logs
`active_project_vanished` so the next occurrence is visible rather than
mysterious, but it cannot recover the id.

---

# Phase 8 — MOB-11 / MOB-12 / MOB-02 (2026-07-31)

Three more, found the same way: by building the tools against the documents the
server actually publishes. **All three are fixed**, in backend commits
`3c50e98` (D6, D7), `0bd1e11` (D8) and `5110d1d` (D8's data tail).

<a id="d6"></a>

## D6 — MOB-12's `timeline` is published as free text ✅ FIXED

M-MOB12-010 [M] and the SRD-W field contract both say **date picker**. The render
block said:

```
modules/forms_engine/render_blocks.py:473
    _f("timeline", "text", "Timeline"),
```

A device is document-driven, so it rendered a text box, and a timeline that
reads "next quarter" or "soon" cannot be sorted, filtered or chased — which is
the entire reason the column exists. There is no data risk in the fix: the row is
JSONB and the value stays a string, now an ISO date.

**Fix:** `_f("timeline", "date", "Timeline")`, fixture regenerated from
`build_documents()`. Reached the handset over `/sync/schemas` with no app
release; mobile needed no code change, because the renderer is document-driven.

<a id="d7"></a>

## D7 — a capture with no community was accepted, approved, and dropped ✅ FIXED

The worst of the three, and the same silent-loss shape as D4.

`community` was missing from `required` on both MOB-11 and MOB-12, though the
field contract in SRD-M and SRD-W says required for each. So a worker could fill
in an entire problem tree without choosing a community, and the record then met
this:

```
modules/mobilization/services.py:2293
    if not community_id:
        logger.warning("Problem-tree submission %s has no community — skipped", submission.id)
        return
```

Ingest accepted it. Review approved it. `materialize_problem_tree` dropped it
with a log line nobody reads. The worker's screen said Sent.

**Fix:** `community` added to `required` on both documents (and `completed_by` on
MOB-12, which the contract also calls required and the device fills from the
session anyway). A community-less capture now comes back as the per-record
`VALIDATION_ERROR` the contract already defines, which the handset shows as
"This could not be sent" with the rule in plain language.

Pinned by `test_capture_without_a_community_is_rejected_not_silently_dropped`,
parameterized over both tools; without the fix it returns `success: True` and
materializes nothing.

**The tail is closed too (2026-08-01, backend `9a9f149`).** MOB-07, MOB-09 and
MOB-10 published `community` optional with identical silent-skip materializers,
and all three now require it. The three are not equally clear-cut and the
difference is worth keeping:

* **MOB-07** — the field contract says "community · Select · required" in as
  many words. Simply a defect.
* **MOB-09 / MOB-10** — their field contracts did not list the field at all. The
  render blocks published it and the materializers could not proceed without it,
  which says the same thing less clearly. Requiring it was **Salim's call**
  rather than something the SRD compelled — and **both SRDs now carry the row**
  (backend `6d97f7c`), so the spec and the documents agree again. MOB-10's row
  keeps the qualifier that matters: *required — not derivable from `assessment`,
  which may itself be unsent.* A mobile prioritization is routinely captured
  against an assessment still in the device's outbox, so at ingest there is
  nothing to derive the community from, and anyone simplifying the field away
  later would reintroduce the silent drop.

So all five community-scoped mobile tools now refuse rather than vanish. Two
tests hold it, one per repo: the backend's parametrized
`test_capture_without_a_community_is_rejected_not_silently_dropped` (five tools),
and mobile's corpus rule *"a document that asks which community also requires
one"*, which walks the vendored documents so a **sixth** cannot arrive without
one. MON-04 is that rule's single exception, and a real one — an attendance
session may legitimately have no community (a training venue), and its
materializer stores the session either way rather than dropping it.

<a id="d8"></a>

## D8 — MOB-02's option lists could not emit ten of the codes its schema pins ✅ FIXED

Five of MOB-02's eight choice fields bound an option list whose item codes and
whose JSON-Schema `enum` were different words for the same things:

| list | list said | schema said |
|---|---|---|
| `trainings` | `monitoring_and_evaluation` | `m_and_e` |
| | `stakeholder_engagement_and_management` | `stakeholder_engagement` |
| | `report_writing_and_documentation` | `report_writing` |
| `languages_spoken` | `pidgin_english` | `pidgin` |
| `core_skills` | `problem_solving_skills` | `problem_solving` |
| `data_applications` | `comm_care` | `commcare` |
| `experience_band` | `1_5_years` … | `1-5` … |

Nothing fails when this happens, which is why it survived. `OptionCatalog` does
the only safe thing with a disagreement: it drops the list codes the schema would
reject and appends the schema codes refdata has never heard of, humanising them.
So the record stays valid and the **worker** pays — "M and e" where the list said
"Monitoring and Evaluation", and every one of those options permanently
untranslatable, because `label_ha` lives on the refdata row that was dropped.
`experience_band` is a required field on which all four options went that way.

The enum is authoritative (`MobilizerScreening.experience_band` carries
`choices=ExperienceBand.choices`; `ScreeningInputSerializer` validates the web's
own captures against the same enums), so the fixture was what was wrong.

**Fix, in three parts:**

1. The ten codes renamed in `modules/refdata/fixtures/commr_option_lists_seed.json`,
   and the same rename applied to mobile's vendored copy at
   `assets/seed/commr_option_lists_seed.json`. Reaches handsets over
   `/sync/reference` with no app release. Safe to rename rather than alias — the
   D3 judgement in reverse — because no submission can hold a list-only code:
   ingest has always validated against the enum that rejects them.
2. `test_bound_option_lists_name_the_same_codes_as_the_schema_pins` walks every
   published document and compares each option-list binding with the `enum`
   beside it. **This is the part that matters**: it is the check that would have
   caught D1's improved-water constants too. All 13 documents pass it now.
3. Migration `refdata/0002_retire_superseded_screening_codes` deactivates the ten
   old rows. `seed_option_lists` upserts by code and cannot tell a rename from an
   addition, so seeding a live instance had left **both** spellings active and the
   web's screening form offered "1-5 Years" twice — one of which the serializer
   then rejects. Deliberately not solved by teaching the seeder to deactivate
   anything absent from the fixture: that would also switch off items an
   administrator added through the API.

---

## Also worth a decision (not a defect)

* **A blank assessment already scores a WASH deficit of 2/10.** `water_sources`
  reads "no improved source selected" as the gap itself, so an untouched form
  ranks WASH worst. Both platforms agree, so nothing is flagged, but any
  server-side view that shows a suggested priority for a barely-filled
  assessment is showing a number computed from nothing. Mobile handles it by
  refusing to present a ranking until at least one scored indicator is answered
  (`NeedsScore.answeredIndicators`); the web detail view (W-MOB09-050) may want
  the same guard.
* **MOB-09 marks nothing required except `sections`.** Section-completeness
  therefore reads as "done" for seven of the eight sections of an empty
  assessment. That is the document's own definition and mobile does not override
  it, but if the intent was that A–G are required, the schema should say so.

# Phase 9 — MON-01 / MON-02 / MON-04 / MOB-13 (2026-08-01)

Seven more, found the same way as every batch before: by building the tools against
the endpoints the server actually serves. **All seven are fixed**, at Salim's
direction, in backend commits `897a7ac` (D10), `b17d553` (D13), `3649112` (D9),
`965a32d` (D11, D12), `ac86a6d` (D14, D15) — plus the new device seam in `10de809`.

Two of them are the worst this project has found, and both are silent.

<a id="d10"></a>

## D10 — a mobile row delta could mutate any tracker on the instance ✅ FIXED

`mon01_row_update` is the **one tool_code that never reaches a review queue**. Every
other capture is a *proposal*, which is why `create_submission` authorizes nothing
beyond authentication; a row delta is applied and auto-approved inside the batch
transaction, so it changes a live document with no human between the wire and the row.

`_apply_mon01_row_delta` looked the tracker up by bare id:

```
modules/monitoring/services.py:2314
    tracker = ImplementationTracker.objects.select_for_update().filter(id=payload.get("tracker")).first()
```

No permission check, no scope check. So a tracker uuid plus a row uuid was a **write
capability over any community on the instance**, for any authenticated device. The web
path had already reasoned about exactly this and gated `patch_row` on
`MANAGE_MONITORING` — the reasoning was simply never carried across to sync. The same
shape as Phase 5's 500-vs-validation blind spot: a rule thought through on one path
and not on its twin.

**Fix:** refuse with `FORBIDDEN` unless the tracker's community is in the actor's geo
scope — the same scope `inbox_payload` filters on, so the rule is symmetrical: *what a
device can be handed is what it can write back.*

The gate is **scope, not `MANAGE_MONITORING`**, and that difference is deliberate:
MON-01 on a handset is a field worker's own activity list by requirement
(M-MON01-010/020), and that role does not hold the permission. Copying the web gate
would have made the mobile requirement unbuildable.

Two things found on the way. `CommunityService.get_community` **does not scope** — it
resolves by id — so the web `patch_row`'s `_community(...) is not None` check is an
existence check wearing a scope check's clothes; `CommunityService.in_scope()` now
exists and asks the question its name asks. And the reason this survived at all:
every user in `test_mon01_row_delta.py` holds *no* geo assignment, which
`scope_queryset` treats as instance-wide, so those tests pass with or without a check.
`mobilization/tests/test_dip.py` had the pattern right for the DIP stream all along.

<a id="d13"></a>

## D13 — the shared inbox cursor could skip review verdicts, permanently ✅ FIXED

`outcomes`, `dip_schedule` and `tracker_rows` share **one** cursor, and
`_merged_cursor` took the plain max of `(updated_at, id)` across all three. But
`list_device_outcomes` pages at 500 while the other two were unbounded. So a device
with more pending verdicts than a page got a truncated list — and any tracker row or
DIP in the same response carrying a later `updated_at` pushed the cursor **beyond the
outcomes that were left behind**. The next pull started after them.

Reproduced on the old arithmetic: two verdicts delivered (10:00, 11:00), a third left
behind at 12:00, one tracker row at 23:00 → cursor came back **23:00**.

A review verdict is the one thing in that stream a device cannot re-derive from its
own data. Nothing anywhere said it had happened.

**Fix:** `_merged_cursor` takes `(items, complete)` per stream and may only advance to
a point **every** stream has fully delivered; a stream that filled its page pins the
cursor to its own last item and the others replay from there. Replay is the cheap side
of the trade — outcomes apply idempotently, DIP days and tracker rows are upserts —
while a skipped outcome is permanent. Progress still holds, because the pinning
stream's own high-water advances every pull.

Both previously-unbounded streams are now paged, which on the hottest mobile endpoint
was its own hazard. **The tracker page counts *trackers*, not rows**: one tracker fans
out to one item per row and the cursor is keyed on the tracker id, so a page boundary
drawn mid-tracker would advance past rows it never sent — the same loss the pagination
exists to prevent. So `inbox_payload` reports completeness itself rather than leaving
the caller to infer it from a row count.

<a id="d9"></a>

## D9 — the inbox's typed slice never declared `tracker_rows` ✅ FIXED

`/sync/inbox` has returned `tracker_rows` since backend phase 16.
`SyncInboxStreamSerializer` declared `outcomes`, `wipe`, `dip_schedule` and
`next_cursor` only, so `frontend/openapi.json` had no such property and any generated
client dropped the field. The prose contract (§7.3) was the only place it existed.
These output serializers exist precisely to document the frozen response shapes, which
makes an undeclared key a contract defect rather than an oversight.

**Fix:** declared, openapi regenerated (an 8-line diff, no other churn). **The general
test is the durable part** — `test_every_pull_stream_key_is_declared_in_its_typed_slice`
walks all three pull streams comparing declared fields against the keys the endpoint
returns, in both directions. Same reasoning as the option-list/enum check added for D8:
an undeclared key is invisible to clients, and a declared key that no longer exists is
a promise the server has quietly stopped keeping.

<a id="d11"></a>

## D11 — a supervision visit that assessed nothing read as complete ✅ FIXED

`focus_areas` had no `minItems` and was not `required`, and `_normalize_focus_areas`
fills a *missing* list out to the fixed 13 rows. So a visit submitted with no focus
areas materialized with a compliance strip of `{done: 0, not_done: 0,
not_applicable: 0}` — indistinguishable from a supervisor who went and found nothing in
place.

**`minItems` could not have fixed it**, which is the part worth keeping: the device
pre-creates all 13 cards (`preset_items`) with `status: ""` until answered, so any
count is satisfied before a single area has been looked at. The rule has to be "at
least one area *assessed*".

**Fix:** a registered validator (`visit_checks.check_supervision`, code
`NO_AREA_ASSESSED`), mirrored on the handset by `MonitoringAugmentation.blocks` — the
sanctioned pair, `register_validator` on the server and `blocks` on the device.

<a id="d12"></a>

## D12 — the NG-phone validator on an attendee never ran ✅ FIXED

`AttendanceRow.phone` carries `validators=[validate_ng_phone_number]`. `_replace_rows`
uses `objects.create`, which **does not run field validators**. So the model promised a
check it never performed, on the web path and the mobile one alike, and a 10-digit
number arrived and stayed. `full_name` was likewise unconstrained on the digital path
— the `ATTENDANCE_EXTRACT_REQUIRED` gate covers only the Tier-B paper flow — and an
attendance row with no name is not evidence of anyone attending.

**Fix:** `visit_checks.check_attendance` at mobile ingest
(`ATTENDEE_NAME_REQUIRED`, `ATTENDEE_PHONE_INVALID`), mirrored on the device.

**Two places it deliberately does *not* go**, both now commented in the code so the
next reader does not "complete" it:

* **not `_replace_rows`.** That runs during materialization, after ingest accepted the
  record and a reviewer approved it. Refusing there drops an approved capture with a
  log line — the silent-loss shape of D4 and D7. Ingest is the last moment the worker
  can still read the number off the person in front of them.
* **not `AttendanceService.create`.** The Tier-B paper path *deliberately* flags an odd
  phone and lets the reviewer accept it — "the sheet itself may be wrong, which is
  worth knowing before payment prefill". Enforcing NG-11 there would silently overrule
  that decision for every committed sheet.

<a id="d14"></a>

## D14 — the DIP inbox minted a 15-minute URL for a device about to go offline ✅ FIXED

`DIPService.inbox_payload` served `_serialize(detail=True)`, which mints a presigned
`catchment_map_url`. Signed URLs are clamped to ≤15 minutes (P-ADR-008) — so the one
thing a handset cannot do with it is the thing the inbox exists for: cache it and go
offline for three days. It was dead before anybody opened the map, and minting it cost
a presign per DIP on every pull of the endpoint every handset hits on every sync. The
prose contract never promised the key, so nothing depended on it.

**Fix:** the inbox passes `signed_urls=False` and keeps `catchment_map_media_id`,
which is what a device actually needs — it can ask for a fresh URL the moment somebody
wants to look. The web detail read is unchanged. The page is also
`prefetch_related("days", "places")` with `day_count` annotated: `_serialize(detail=True)`
walks both relations and falls back to `dip.days.count()`, so unprefetched it was three
queries per plan — four plans cost 14 queries where the page now costs 8 regardless.

<a id="d15"></a>

## D15 — the SRD named the wrong stream for My Schedule ✅ FIXED

M-MOB13-010 said My Schedule was "offline-cached via reference stream". It is the
**inbox** stream (`dip_schedule`, §7.5). The reference stream carries refdata only —
and communities are not in it either, a distinction that has already cost this project
a wrong assumption once. The row now also records that "assigned to their team" is
delivered as the device-user's geo/project scope, because **no Team model exists**.

Related, and fixed in the same pass: `ImplementationTrackerService.inbox_payload`'s
docstring claimed it returned "rows the device-user is responsible for (M-MON01-010)"
while filtering only on geo scope. `responsible` is a free-text column, not a user
reference, so the server cannot honour that requirement and should not claim to. It
delivers every row in scope and **the device offers "mine" as a filter** — a guess must
never be what decides whether somebody can see their own work.

## The new device seam — attendance sheets (not a defect, a gap)

`M-MON04-030` says mobile's role **ends at the photo**. That sentence had nowhere to
land, on either side:

* **No endpoint a handset may call.** A device could upload bytes to `media_svc` and
  then had no way to attach the id to anything — no media key in the sync record
  envelope, no published document using the `photo` widget, and
  `POST /attendance-extracts` demanding `MANAGE_MONITORING` *and* a live Tier B.
* **`uploaded` was a dead end even so.** `save_review` and `commit` both refused
  anything that was not `ready_for_review`, and `_collect` no-ops without a `job_id`.
  So a parked sheet could never become a session on **any** instance, with or without
  the AI tier.

Both halves are closed (backend `10de809`, contract §7.7):
`POST /api/v1/attendance-sheets` parks a sheet with `IsAuthenticated` only
— **no `manage_monitoring` and no AI tier**, because parking evidence is not an AI
action and an instance with Tier B off must still accept the paper a worker collected;
`community` is scope-checked with the same helper D10 added. `save_review` now accepts
an `uploaded` extract and promotes it, so a reviewer **types the rows off the
photograph** with Tier B off, and `commit`'s gate is untouched. Tier B, where present,
only replaces the typing (`POST /attendance-extracts/{id}/digitize`).

**What still does not exist, stated plainly:** the upload is a single presigned PUT
with a ≤15-minute URL, **not resumable**. M-SYS-031's chunked upload has no server
counterpart, which is why mobile Phase 9 ships a bounded-retry single PUT.

*(Updated 2026-08-03: that last clause used to end "…and Phase 11.2 has something
real to build against". It was measured in Phase 11.2 and the answer was that there
is nothing worth building at these file sizes — see **D18** below.)*

# Phase 11 — media pipeline & device care (2026-08-03)

## D16 — `media.sha256` describes what the device sent, not what is stored ⚠️ OPEN (documentation, not code)

Found while closing 11.1 by comparing a real photograph end to end on an Infinix
X6837. Everything about the trip was correct — and one number did not match, which
is worth understanding rather than shrugging at.

The device photographed a sheet, `MediaVault` wrote it app-private with the sha256
of the **plaintext** as its filename, and the four-step upload parked it. Then:

```
device   vault file  72b17db0…ee1a.bin   207 594 bytes on disk (= 207 566 plaintext + 12-byte nonce + 16-byte MAC)
device   screen      "203 KB"            = round(207 566 / 1024)
server   sha256      72b17db0…ee1a       ✅ identical
server   size        231 291             ❌ 23 725 bytes larger than the device sent
```

**The cause is deliberate server behaviour, not corruption.**
`media_svc.services.process_image` runs after `confirm`, EXIF-strips the image
(keeping only DateTime and GPS, per architecture §10.3), re-encodes it with Pillow
and **writes the object back over the same `bucket_key`**, then sets
`media.size = len(clean_bytes)`. A re-encode at a different quality/subsampling
than `image_picker` used can easily come out larger, which is what happened here.

It does **not** update `sha256`. So after processing — which is *every* image —
the stored `sha256` describes bytes that are no longer in the bucket.

**Why this matters even though nothing is lost.** The field looks exactly like an
integrity check and is not one. Anybody who later adds "verify the stored object
against its recorded digest" — the obvious hardening, and a reasonable ask for a
document of record — will find it fails for every image on the instance, and will
be unable to tell a re-encode from a corruption. That is the same shape as the
tests in D1/D3 that *pinned defects in place*: a plausible-looking assertion built
on a misunderstanding.

**No code change proposed.** EXIF-stripping is right, and re-encoding is how it is
done. What is wrong is that nothing says so. Suggested:

* Rename the concept in the contract, or document it where it is declared:
  `sha256` is the **device's provenance claim about the bytes it uploaded**, and it
  is not re-derivable from storage after processing.
* If storage integrity is ever wanted, `process_image` should record a *second*
  digest of what it wrote (`stored_sha256`), leaving the device's claim intact.
* Mobile's comment in `attendance_sheet_uploader.dart` said the server "stores it
  and does not verify it". Corrected to say it **cannot** verify it after
  processing — a weaker and truer statement.

## D17 — the Org Profile does not come from the reference stream ⚠️ OPEN (spec/plan error)

**Exactly the D15 shape, in a different requirement**, and found the same way:
by looking for the stream before writing the puller.

BUILD_PLAN task 11.5 and M-MOB03-010 both say the Organization Profile is read
"from reference stream". It is not there, and the reason it *looks* like it is
makes this worth writing down: the reference stream **does** carry a key called
`organization` — but that is `ExternalOrganization`, the registry of partner
organisations operating in a community (already rendered by MOB-04's community
detail as "organizations"). It has nothing to do with the deploying
organisation's own MOB-03 profile.

The real MOB-03 record is an `organization.models.Organization` **singleton**
(`singleton=1`, `org_name` + `logo_media_id` as columns, the other 18 compliance
elements in `profile`/`compliance` JSONB). It is on **no sync stream at all**.
What exists is a plain REST endpoint:

```
GET /api/v1/organization/profile        permission_classes = [IsAuthenticated]
  → { org_name, logo_media_id, logo_url, profile{…}, compliance{…} }
```

`IsAuthenticated` only, so **a handset may already read it** — no backend change
is needed for 11.5. Two consequences for the mobile side, both recorded here
because they are contract facts rather than choices:

1. **It needs its own pull into a local mirror**, the same special case as
   `GET /api/v1/projects/{id}/communities` (which is also not reference data, and
   which cost this project a wrong assumption once already). An offline-first app
   cannot render a live call.
2. **`logo_url` is a ≤15-minute presigned URL** (`MINIO_SIGNED_URL_TTL_MINUTES`,
   via `MediaService.resolve_download_urls`). That is **D14 again** — a
   short-lived URL handed to a device that is about to be offline for days. So the
   logo has to be fetched into `MediaVault` at pull time and rendered from there;
   caching the URL is useless, and caching only `logo_media_id` means the logo
   never appears offline.

**Suggested fix at the source:** correct M-MOB03-010's provenance wording the way
D15's row was corrected, and consider whether the org profile belongs on the
reference stream after all — it is small, changes rarely, and every device wants
it, which is the exact profile of the data already on that stream. That would be a
contract addition, so it is a decision rather than a defect.

## D18 — chunked upload cannot be expressed on this storage layer at the sizes we move ✅ CLOSED AS A DECISION

Not a defect on either side. This is the measurement that turned "the backend is
missing a feature" into "the feature would do nothing", and it is recorded so
nobody spends a phase on it twice.

**The plan (task 11.2) said: build a multipart/resumable upload counterpart in the
backend, then the mobile half.** Reasonable — the backend has zero
chunk/multipart/resumable code and `media_svc` issues one presigned PUT with a
15-minute TTL. So the obvious move is S3-compatible multipart, which the `minio`
SDK already supports (`_create_multipart_upload` / `_upload_part` /
`_complete_multipart_upload`, plus `get_presigned_url` with `extra_query_params`
for per-part presigned URLs).

**Measured first, against this stack's own MinIO, before writing any of it:**

| parts | result |
|---|---|
| one part of 64 KiB | accepted |
| one part of 200 KiB | accepted |
| 5 MiB + 64 KiB tail | accepted |
| 4 MiB + 64 KiB tail | **rejected — `EntityTooSmall`** |
| plain `put_object` of 1 KiB | accepted (a normal PUT has no floor at all) |

So MinIO enforces S3's rule: **every part except the last must be ≥5 MiB.** A sole
part is the last part, so it has no floor — which is exactly why the trap is easy
to miss in a unit test that uploads one small part and passes.

**What that means for this system.** A photographed attendance sheet measured
184–231 KB in Phase 11.1 (the device caps the long edge at 2000 px, deliberately).
At that size multipart yields **exactly one part** — byte-for-byte the single PUT
already shipped, plus three extra round trips, and **no resumability at all**.
`MEDIA_MAX_UPLOAD_BYTES` is 25 MB, so even the theoretical ceiling is 5 parts, and
nothing in this system uploads 25 MB from a handset.

**The design that would work, and why it was not built.** Real sub-5 MiB
resumability means abandoning multipart: each chunk becomes its own object via a
plain presigned PUT (no floor), the device records which chunks landed, and the
server assembles them afterwards — streaming chunk-to-chunk in a worker so it never
holds the whole file, then GC'ing the chunk objects on complete or abort.
`compose_object` cannot shortcut this, because server-side copy parts carry the
same 5 MiB floor.

That is a new model, roughly four endpoints, a Celery task and temp-object
lifecycle on the server, plus matching state on the device — to avoid re-sending
~130 KB when a link drops. **Salim's call (2026-08-03): don't build it.** A 200 KB
PUT takes ~80 s even on a 20 kbps link, comfortably inside the 15-minute URL, and
the existing uploader already retries with a **fresh** signed URL and a bounded
attempt count, which is the resilience a short TTL actually demands. Revisit if
pilot data shows uploads failing in the field.

**Corrected at the source rather than left to rot**, since three documents pointed
at work that will not happen: `docs/sync-contract-v1.md` §7.7 now carries the
measurement table and the reasoning; **M-SYS-031's own wording in `srd_mobile.md`
was re-scoped** from "upload via resumable chunks" to a Wi-Fi/charging preference
with bounded retry and a fresh URL per attempt; and the mobile comments that
promised "Phase 11" resumable chunks now say what was decided instead.

**The generalisable part:** the requirement was written against a mental model of
HTTP uploads, not against the storage product underneath it, and the two disagree
only below 5 MiB — which is the entire range this app operates in. **Measure the
floor before designing to the ceiling.** Same shape as the Phase 7/8 corpus lesson:
a spec's prose and the data the system actually produces are different sources, and
only one of them is authoritative.
