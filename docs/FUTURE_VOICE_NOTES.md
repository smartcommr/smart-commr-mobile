# Voice notes on long-text fields — a guide for building this later

**Status: dropped from Phase 11 on 2026-08-03, at Salim's direction. Not
deferred-and-forgotten — this file is the hand-over.**

BUILD_PLAN task 11.4 was "voice-note affordance on long-text fields [S]"
(M-SYS-041). It was dropped because **three gates stand in front of it and none
of them is mobile's to open alone** — so building the mobile half now would
produce a control that cannot send, attached to a field no document publishes.
Each gate is described below with what it would actually take.

Nothing here is a criticism of the idea. The accessibility case is real and is
the reason to come back to it.

---

## Why this is worth building

The users this app is for include field workers whose spoken Hausa or English is
stronger than their written. On a 5-inch screen, in a settlement, the fields
they skip are the **long-text** ones — and a skipped narrative is usually the
answer a reviewer most wanted, because it is the one that explains the numbers.

So a voice note here is not a convenience feature. It is the difference between a
worker recording what they saw and recording nothing. That is M-SYS-041's whole
point, and it is why the widget already exists in the contract rather than being
somebody's idea.

## What already exists (more than you would expect)

The plumbing anticipates this feature, so the mobile work is genuinely small once
the gates are open:

| Piece | State |
|---|---|
| `voice_note` in the rendering contract | **Defined** — `widget_matrix.json`, `json_schema_types: ["string"]`, constraint `max_seconds` |
| Mobile parser | **Done** — `form_schema_doc.dart` maps `voice_note` → `FieldWidget.voiceNote` and reads `max_seconds` |
| Mobile renderer | Renders an honest "available soon" tile and never blocks Submit (`isAnswerable` is false) |
| `MediaIndexEntries.kind` | Already documents `photo \| voice_note \| signature` |
| `MediaVault` | **Needs no change.** It stores arbitrary bytes under a caller-supplied `kind`, AES-GCM at rest, addressed by the sha256 of the plaintext |
| Remote wipe | Already destroys the media key and directory, so a note dies with it |
| FLAG_SECURE / encrypted DB | Already cover the surface |

## Gate 1 — the server rejects audio outright

`modules/media_svc/enums.py` defines `MediaKind` as `image`, `document`, `other`,
and `ALLOWED_MIME` in `media_svc/services.py` maps every one of those to image
and PDF types only. So `POST /api/v1/media/uploads` answers
`VALIDATION_ERROR: MIME type 'audio/…' is not allowed` for any audio at all.
**A recorded note cannot leave the handset today.**

To open it:

- Add `MediaKind.AUDIO` and its MIME allow-list. `audio/mp4` / `audio/aac` /
  `audio/ogg` covers what modern Android records; add `audio/amr` only if the
  low-end handsets in the fleet need it, because it is the one that will still be
  there in five years.
- **`process_image` must not run on it.** That task opens the object with Pillow
  and writes it back; pointed at audio it will fail, and the failure would land
  after a successful upload where nobody is looking.
- If `max_seconds` is to be enforced server-side rather than trusted, a duration
  probe is needed. Consider whether it is worth a media dependency in the
  backend; the device already caps recording, and the reason to check anyway is
  that the device's cap is a client-side promise.
- `MEDIA_MAX_UPLOAD_BYTES` is 25 MB, which is generous for audio. No change.

## Gate 2 — an answer cannot carry a media id, and the ordering is the hard part

The sync envelope **has no media key**. The contract says so in as many words
(`docs/sync-contract-v1.md` §7.7: "a sync record has no media key, and no
published document uses the `photo` widget").

MON-04's camera path works *around* this rather than solving it: the photograph is
not a form answer at all. It is evidence, parked by its own endpoint
(`POST /api/v1/attendance-sheets`) and linked by the session's activity title. A
`voice_note`, by contrast, **is** a form answer — a `string` in the payload,
holding a media id or a digest — and there is nothing on the ingest side to
resolve such a value against.

Two routes, and the choice matters:

1. **A media key in the envelope.** Cleaner conceptually, but it forces the
   question below.
2. **An evidence-style endpoint keyed on the submission's `client_uuid`**, the
   way the attendance sheet is keyed on its session. Less elegant, but it reuses
   a path that is already proven on hardware, and `client_uuid` is the one
   identifier a device always knows (the D4 lesson: never key on an id the server
   mints).

**The genuinely hard part is ordering, not plumbing.** A form and its audio are
two uploads of very different size, and Phase 5's head-of-line lesson is
load-bearing here: **the form must never wait for the media.** So the normal case
on a handset that syncs once a day is that the submission arrives and the audio
does not — for hours or days. That means:

- The server must accept a record whose media id refers to nothing yet, and
  resolve it later. A validation error there would reject good work for a reason
  the worker cannot act on.
- A reviewer must be able to see "there is a note attached that has not arrived
  yet", which is a review-screen change, not just an ingest one.
- And the reverse — audio arriving for a submission that never does — needs a
  sweeper, or object storage slowly fills with orphans.

Decide this before writing code. It is the part that will otherwise be discovered
half-built.

## Gate 3 — no published document uses it, so there is nothing to render

Zero of the thirteen published documents carry a `voice_note` field. (Nor a
`photo`, nor a `signature`.)

Building the control now would mean building a renderer for data that no document
produces, tested only against fixtures written by whoever built it. **This
project has already learned what that is worth twice** — the Phase 7/8 finding
that "a shared golden corpus proves two implementations agree; it says nothing
about whether either matches the data the documents actually emit", and the
Phase 9 MON-04 parser that took four attempts because a parser agreeing with its
author is not evidence.

So the first move belongs on the **web/backend** side, not here: put a
`voice_note` on a document that genuinely wants one — the narrative fields in
MOB-11/MOB-12, or MON-02's observation notes are the natural candidates — and the
mobile work then has a real target and a real fixture.

## What mobile would then need

Small, in this order:

1. **A recording dependency.** `record` is the usual choice. Licence-check it and
   every transitive package, the way Phase 9 did for `image_picker` (five
   packages, all BSD-3-Clause) — the OSS distribution model makes this a release
   gate, not a formality (12.5).
2. **A record/play control** beside the long-text field, honouring the
   `max_seconds` the parser already reads. It belongs in `field_view.dart`'s
   registry as a straight swap for the "available soon" tile.
3. **Generalise the uploader.** `AttendanceSheetUploader` is attendance-specific
   in exactly one place — `_park` posts to `/attendance-sheets`. Steps 1–3
   (`POST /media/uploads` → `PUT` → `confirm`) are generic and already handle the
   presigned-url expiry and the non-idempotency correctly. Lift those into a
   shared uploader and let the final step vary. Do it *then*, not speculatively.
4. **Count audio against the storage budget** (11.3). A 3-minute note is roughly
   1.5 MB at 64 kbps, so a talkative round is a real budget item in a way that a
   photograph or two is not — and the 80% banner and pruning rules were written
   with images in mind.
5. **Re-add the manifest permission.** `RECORD_AUDIO` was removed when this was
   dropped (it had been declared since Phase 9 and used by nothing, which is a
   microphone permission a worker can see and no feature behind it).

## The one product decision to make first

**Is the note the answer of record, or an attachment to a typed one?**

- **The answer of record**: every downstream consumer must play audio — the web
  review screen, exports, the PDF — and a reviewer cannot search, skim, or
  aggregate it. For a narrative field feeding a report, that is a real loss.
- **An attachment**: the review screen keeps working, and a worker can speak now
  and type later. But nothing guarantees the typing ever happens, so the field
  may end up empty with a note nobody opens.

The SRD does not say which, and it changes the schema: a bare `string` media id
versus a companion property alongside the text. The closest precedent in this
codebase is the "others, specify" companion from Phase 6, which rides the choice
it qualifies inside the same value — worth reading before deciding.

## The same three gates apply to `photo` and `signature`

Both are parsed, both render the honest tile, neither is used by any published
document, and **`signature` has no BUILD_PLAN task at all** — it has been sitting
in the "Phase 11 media pipeline" comment without a plan item behind it.

MON-04's camera path is *not* the `photo` widget: it is an evidence path that
happens to use a camera. If a document ever publishes a `photo` field, Gates 2
and 3 apply to it unchanged, and Gate 1 is already open for images.
