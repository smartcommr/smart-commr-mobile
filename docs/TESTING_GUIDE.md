# Testing Guide — per build phase

What you need set up, and what to exercise by hand, for each phase of `BUILD_PLAN.md`. Automated coverage lives in `test/` and CI; this guide covers the **environment prerequisites and the manual/field checks that CI can't do**.

## One-time environment setup

### Shell (add to `~/.zshrc`)

```bash
export ANDROID_HOME="$HOME/Library/Android/sdk"
export JAVA_HOME="/opt/homebrew/opt/openjdk@17"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$JAVA_HOME/bin:$PATH"
```

### Emulators (already provisioned — see `emulator -list-avds`)

| AVD | Image | Purpose |
|---|---|---|
| `commr_api35` | Android 15, arm64 | day-to-day development |
| `commr_api30_lowram` | Android 11, arm64, RAM capped at 2 GB | low-end field-device proxy |

> True **API 26 (minSdk)** behaviour cannot be emulated on Apple Silicon (no arm64 images below API 30) — verify minSdk paths on the **physical low-end device**.

Start one: `emulator -avd commr_api35` (add `-wipe-data` for fresh-install tests).

### Backend (from Phase 2 on)

The real backend lives at `~/Desktop/projects/personal/smart_comm-r` (contract: `docs/sync-contract-v1.md`).

```bash
cd ~/Desktop/projects/personal/smart_comm-r && docker compose -f docker-compose.dev.yml up
```

- Emulator reaches your Mac at `http://10.0.2.2:<port>`.
- Physical phone: `adb reverse tcp:<port> tcp:<port>`, then use `http://127.0.0.1:<port>`.
- `management/commands/fake_device.py` is the reference sync client when debugging contract disagreements.

### Physical devices

- **Your Android phone** — needed for: camera (QR in P2, photos in P9/P11), real GPS accuracy (P4), biometrics (P1/P2), haptics + one-handed use (P10). Enable Developer options → USB debugging.
- **Low-end reference device** (2 GB Tecno/Itel class) — required for P12 gates (cold start ≤ 3 s, 60 fps, battery ≤ 2%/day); use it earlier whenever a phase feels slow on `commr_api30_lowram`.

### adb cheat-sheet (used throughout)

```bash
adb shell cmd connectivity airplane-mode enable|disable   # offline simulation
adb shell svc wifi disable && adb shell svc data disable   # granular network kill
adb shell am force-stop africa.ehealth.smart_commr         # process kill (no cleanup)
adb reboot                                                  # durability tests
adb emu geo fix <lng> <lat>                                 # mock GPS (emulator console)
adb shell dumpsys battery set level 15 / set ac off         # battery states
adb shell cmd jobscheduler run -f africa.ehealth.smart_commr <job-id>  # force WorkManager
adb uninstall africa.ehealth.smart_commr                    # fresh-install tests
```

---

## Per-phase checklist

### Phase 1 — Foundation
- Fresh install (`adb uninstall` → `flutter run`): seed loads; relaunch → **no duplicate seed rows**.
- Airplane mode → lock the app → PIN unlock succeeds fully offline.
- Idle 5 min (use the debug-shortened threshold) → auto-lock; backgrounding past the threshold → lock.
- Attempt a screenshot → **succeeds**. `FLAG_SECURE` was removed 2026-08-13, so
  this check is now the opposite of what it was: a blocked screenshot means the
  flag came back by accident. See `docs/SECURITY_POSTURE.md` §1.
- Field kit renders in **both locales** (Hausa strings are ~20% longer — check truncation).
- Geo picker cascades state → LGA → ward → settlement offline.

### Phase 2 — Auth & provisioning
- Backend up (docker-dev). Fresh install **offline** → blocking "first sign-in needs internet" explainer.
- Online first login → device binding → initial sync gate completes; kill mid-initial-sync → resumes from per-stream cursor.
- QR server entry → **physical phone** (camera).
- Token expiry: fault server short-TTL mode → 401 → silent refresh → retry; refresh failure → session-expired hook, capture still works.
- **AC-M-SYS-004-A** (scripted): airplane mode + expired token + correct PIN → Home, full capture.

### Phase 3A/3B — Capture framework
- Golden corpus (`test/golden/rendering/`, vendored from the backend): every published document parses, coverage holds, vocabulary has not drifted. Re-sync with `bash tool/sync_rendering_corpus.sh`, then run `flutter test test/core/rendering_conformance_test.dart` and fix what it reports.
- On device, open one tool of each mode: `sectioned` → Section Hub with ticks and "n missing" (MOB-04), `wizard` → steps + review with jump-edit (MOB-02), `form` → single screen (MOB-05).
- Kill-and-resume: swipe from recents AND `adb shell am force-stop` mid-entry → reopen → exact resume, including reference answers showing names not codes ("Kano", not `NG-KN`), and "Continue · n of m" on the tile.
- Add-card: add → title from `item_label_field` → swipe-delete → confirm sheet → Cancel keeps, Delete removes (check the draft payload with `adb`-pulled DB or a follow-up resume).
- Skip logic: answer a conditional field, then remove its condition → the field hides **and** its answer is gone from the submitted payload (contract §6).
- Validation blocks with plain-language messages in the active locale; bounds (min/max), text length and repeatable minimums all explain themselves.
- photo/voice/signature/geo_point/computed and unmirrored reference pickers show honest "Available soon" tiles and never block Submit.
- **Layout at real geometry**: widget tests use different font metrics from the device, so check tiles and tight rows in an attached run — the reference-phone AVD is where a few-pixel overflow shows up.

### Phase 4 — MOB-04 vertical slice
- Emulator: `adb emu geo fix` for scripted accuracy values (≤ 50 m accept, "use anyway" below, "no fix" never blocks).
- **Physical phone outdoors**: real fix acquisition time and accuracy behaviour.
- Duplicate guard: map the same settlement twice in one ward → warning sheet → Continue-flagged (badge on the card) and Open-existing (capture stays a draft).
- After a capture, check the payload carries geo **entity ids** (`state`/`lga`/`ward` as UUIDs, not codes) — the server silently fails to materialize a community otherwise.
- **Durability rig** (built this phase, reused forever):
  - `flutter test integration_test/durability_test.dart -d <device>` — a queued capture survives closing and reopening the real encrypted database.
  - `bash tool/durability/run.sh` — airplane mode → capture → force-stop → reboot → still queued, driven through the UI. **Needs a provisioned device** (server set, signed in, `DEV_PIN`, mob04 schema synced) and keeps the app installed throughout.
  - **Gotcha:** `flutter test`/`flutter drive` *uninstall* the app when a run ends, which wipes provisioning and app data — never sandwich a provisioning-dependent step between two of their runs.
  - `uiautomator dump` reads Flutter labels from **`content-desc`**, not `text`, and each node carries an empty `text=""` first; `tool/durability/find_node.py` parses per node for this reason.
  - Cold start: compare against the 3 s budget on a **release** build only (debug runs 2–4× slower).

### Phase 5 — Sync engine
- Real backend round-trip: capture n → reconnect → server has exactly n; double-push → byte-identical replay, 0 duplicates.
- Fault server: timeout, 500, unknown-schema (→ requeue), wipe instruction (→ key destroyed, first-run state).
- Compressed 3-day-offline sim: n records, two process kills, reconnect → converged states.
- Background: `adb shell cmd jobscheduler run` to force the WorkManager task; charge states via `dumpsys battery set`. Remember: foreground triggers are the primary path — background is bonus.
- Rejection → needs_attention with plain-language reason → fix-and-resubmit creates a linked version.
- **A poison record must not block the queue.** Make one record the server 500s
  on, queue two more behind it, and confirm the first surfaces as "Needs a fix"
  while the other two send. Before the 2026-07-30 fix, one such record stopped
  the outbox indefinitely and looked exactly like "sync is broken".
- **CHECK THE PORT FIGHT FIRST, before believing anything about sync.** If a host
  `manage.py runserver` is bound to `127.0.0.1:8000`, the loopback bind beats
  docker's `*:8000`, so the emulator's `10.0.2.2:8000` reaches the **host**
  process while `docker compose exec` inspects the other one. They share the
  database, so records appear to arrive from a server that is not the one
  answering — half-consistency that makes every reading untrustworthy. This cost
  days in Phase 5:

      lsof -nP -iTCP:8000 -sTCP:LISTEN     # expect ONE listener

  Two listeners → stop and resolve it, or point the device at docker by LAN IP.
- **When sync misbehaves, instrument the code — do not read the UI or trust the
  diagnostics log's silence.** Tagged `debugPrint`s through
  `syncNow`/`_run`/`_nextBatch`/`_applyFailure` plus an attached `flutter run`
  found in twenty minutes what days of reading screens had not, and disproved
  three standing theories on the way (detail-bearing log entries dropping,
  SQLCipher, a wedged `_inFlight`). An empty sync log can simply mean nothing
  succeeded.

### Phases 6–8 — Stakeholders/Resources, Needs/Prioritization, Trees/Screening
- Mostly unit/widget tests. Quadrant + scoring goldens byte-compared in CI, fixtures **sourced from the backend repo** (`tool/sync_needs_scoring_corpus.sh`, `tool/sync_rendering_corpus.sh`).
- Supervisor-role account fixture for MOB-02 tile gating.
- **A passing corpus does not mean the rules are right.** Every needs-scoring
  fixture uses option codes the published lists cannot actually emit, which is
  how three cross-repo defects survived it — see `docs/BACKEND_SCORING_FIXES.md`.
  When a shared rule changes, add a fixture whose codes come from the refdata
  seed, not from the spec's prose.

#### Phase 6, on hardware (what the widget tests cannot see)
- **Reading a text field's label on device.** You cannot, from a
  `uiautomator` dump — Flutter gives the label to Android as `hintText` and
  the XML has no column for it. (`screencap` used to be ruled out too; since
  2026-08-13 it works, so a screenshot is now a legitimate way to read one.) For
  anything where the *label* is under test (MOB-05's reason prompt), attach
  `flutter run` and read the widget tree instead:

      flutter run -d emulator-5554 --dart-define=INSTANCE_URL=http://10.0.2.2:8000 &
      # take the ws-uri from the "Dart VM Service" banner
      dart run tool/durability/widget_tree.dart ws://127.0.0.1:PORT/TOKEN/ws /tmp/tree.txt
      grep -oE 'Text\("[^"]+"' /tmp/tree.txt | sort -u

  Only *built* widgets appear, so scroll the target into view first.
- **MOB-05 quadrant card at real font metrics.** Set Influence/Interest to
  each of the four pairs and watch the card and the reason prompt change. The
  suite measures text with a test font; a small clip only shows on the device
  (Phase 3B gotcha 4). Do it in **both languages** — "A Gamsar da Su" is the
  widest label on the card.
- **Others companion.** Tick Others in Engagement strategy, type a value,
  submit, then re-open the record from the community's people list: the
  payload entry reads `others:<your text>`, and the list shows
  "Others: <your text>", never the raw code.
- **Edit window** — scripted: `bash tool/durability/stakeholder_edit.sh`.
  Captures offline, withdraws, corrects, reconnects. It prints the person's
  name at the end; finish the check on the **server**, because the device
  shows one row whether or not the correction forked the record:

      Submission.objects.filter(payload__name='<name>')   # must be exactly 1

  By hand, the pair worth seeing is both states: an unsent record offers
  "Change this", a sent one says it is already with the supervisor and offers
  nothing. Seeing only one of the two proves nothing.
- **Community pre-link.** Community detail → People → Add a person: the
  Community field is already answered. Then open MOB-05 from the *capture
  grid* with a half-finished draft for another community — it must keep its
  own answer.
- **MOB-07 completed-by.** Fresh draft shows the signed-in user's name;
  change it, leave the tool, come back — the change survives.
- **Hausa sweep** (6.6): switch to Hausa and walk every screen this build has,
  at the smallest handset available. Expect English option labels and English
  field labels — that is the known backend content gap
  (`docs/l10n/README.md`), not a device fault. What must **not** appear is
  clipped text, an overlapping chip, or a crash on any screen showing a date.
- **6.6: book the native Hausa reviewer.** The packet is
  `docs/l10n/hausa_review.csv`, regenerated with
  `python3 tool/l10n/review_packet.py`. Nobody has signed off yet; the
  automated gate covers layout, not wording.

#### Phase 7, on hardware (what the widget tests cannot see)
- **The point of every check here is the *number*, not the screen.** The server
  re-scores each assessment on approval and flags `score_mismatch` when its
  figures differ from the device's, so what has to be verified is that the two
  agree on real data — which no on-device screenshot can tell you. Read the
  server, as the Phase 6 edit-window check does.
- **Section H at real font metrics, in Hausa** — scripted:
  `bash tool/durability/needs_hausa.sh`. Switches the app to Hausa, walks Section
  H, greps logcat for `RenderFlex overflowed`, and switches back so the next run
  is not stranded. **Passed 2026-07-31**, zero overflows. An overflow reaches the
  console, never the widget tree, so no `uiautomator` dump can show it — logcat
  is the signal. (A screenshot shows the *clipped layout* since FLAG_SECURE was
  removed, but never the overflow warning itself.)
  - Expect the section and question labels to stay **English** even in Hausa:
    those come from the document, and MOB-09 publishes every `ha` string empty
    (the open M-SYS-040 data gap). The tool *tile* IS localized
    ("Bukatun Al'umma"), which is the distinction to keep straight when writing a
    selector.
  - By hand, the two worth staring at are Hausa's "Mayar da jerin da aka ba da
    shawara" in a `TextButton` and "Ana buƙatar kayan aiki" in a badge.
- **The drag** — scripted: `bash tool/durability/needs_ranking.sh`. Answers one
  sector question, confirms the ranking, drags row 2 above row 1, and checks the
  override reached the payload and that Done refuses it without a reason.
  Re-runnable: it clears an override a previous run left behind rather than
  demanding a fresh draft, so it also exercises the resume path. **Passed
  2026-07-29** — the widget test's ten-step gesture is a `tester.drag` artefact,
  not a gesture-arena problem.
  - **If a drag ever "fails" on device, suspect the injection first.**
    `adb shell input motionevent` cannot compose a gesture across invocations —
    each call is a separate process, so the MOVEs never join the DOWN's pointer
    stream. A stepped injection here reordered nothing and looked exactly like a
    real arena failure. One slow `input swipe` (~1.2 s, slow enough not to be a
    fling) works first time.
  - By hand, the pair still worth seeing is the round trip: drag, type a reason,
    then drag back to the suggested order — the reason must disappear with the
    override, not linger.
- **Device and server agree on the scores.** Capture an assessment with a
  spread of answers, confirm the ranking, submit, approve it server-side, then:

      NeedsAssessment.objects.latest('created_at').score_mismatch   # must be False

  Until the backend lands D2 (`docs/BACKEND_SCORING_FIXES.md`) this will be
  **True** whenever `school_status` is answered as anything but
  `non_functional` — expected, and the reason that note exists. Answer only the
  Health/WASH/Protection sections to see a clean `False` in the meantime.
- **The re-confirm flow needs a kill to be believed** — scripted:
  `bash tool/durability/needs_reconfirm.sh` (passed 2026-07-31). By hand: confirm the ranking, go
  back into a sector section and change an answer that moves the worst sector,
  then **force-stop the app** before returning to Section H. On relaunch it must
  still say the scores changed: the whole design rests on that fact living in
  the draft row rather than in memory.

      adb shell am force-stop africa.ehealth.smart_commr

- **MOB-10's step count is derived, so watch it change.** Pick an assessment,
  tap Next, and the wizard should gain one step per identified need with the
  progress dots growing to match. Remove a need from its own step: the dots
  shrink and you land on the following need, not on a step that no longer
  exists.
- **Prioritize an assessment that has never been pushed** — scripted:
  `bash tool/durability/needs_to_prioritization.sh`. Captures both tools in
  airplane mode, reconnects, and reads the verdict out of Postgres rather than
  off the screen. **Device side passes; the server-side assertion FAILS on D4**
  (`docs/BACKEND_SCORING_FIXES.md`) — `materialize_prioritization` matches on
  `NeedsAssessment.id`, which no device can know, so the link never resolves and
  the sector tie-break reads 0.0 for every need. Leave the assertion failing: it
  is the regression test for that fix.
  - **Watch for a null project.** A submission is stamped with whatever project
    was active when its *draft* was created. If the chip ever reads "No project
    selected", captures made in that window carry no project — fixed for the
    pickers (they now admit a null project) but still worth noticing, because
    every project-scoped view has the same shape.
  - If the outbox will not drain and the **sync log is empty**, that is the open
    Phase 5 defect, not this tool. It is why this scenario reads the server
    directly.

- **The ranked result is arithmetic, so try to break it.** Give two needs
  identical impact/actionable/resources answers and check the order matches
  capture order — the server sorts stably and Dart does not, so this is the
  case that would diverge silently (the server never compares MOB-10 rankings;
  see D3 in the backend note).
#### Phase 8, on hardware (what the widget tests cannot see)
- **The whole chain, offline** — scripted:
  `bash tool/durability/tree_to_analysis.sh`. Captures MOB-11 and then MOB-12 in
  airplane mode, force-stops mid-tree to prove the resume, reconnects, and reads
  the verdict out of Postgres. **Passed 2026-07-31** from a clean provision:
  both records materialized, both tree levels intact, and the row carrying
  `Parents distrust the vaccine team; Rumours after the last round`.
  - **Run it on a device with no half-finished MOB-11/12 draft.** A complete run
    leaves none, but an interrupted one leaves a blank problem row behind, and
    the next run's Send is then refused for a missing `reported_problem` — which
    reads like a product bug and is not one. `provision.sh` clears it.
- **A repeatable inside a repeatable is the thing to watch by hand.** MOB-11 is
  the corpus's first, and a nested add-card screen is where a form gets lost:
  add a cause, add a deeper cause inside it, Done, Done, and check the card list
  still shows *one* cause. Then open the tree.
- **Suggestion chips: take the LAST one.** The defect this phase found only
  appears when a single chip is left — the framework merged the strip's heading
  and that last chip into one semantics node, so a tap in its upper half hit the
  heading and did nothing. Fixed with `explicitChildNodes`, but the shape
  recurs (Phase 7's ranking rows, Phase 6's group clusters), so when a tap
  "does nothing", **dump the screen and look at what the node actually is**
  before suspecting the write.
- **The chips must come from THIS community, and from an unsent tree.** Capture
  a tree for community A, then open MOB-12 against community B: no chips. That
  is M-SYS-010 in miniature and no widget test proves it against the real
  document.
- **MOB-02's two rules are the gate, not the red line.** Type a ten-digit phone
  and press Next: before this phase the control drew a red line and let you
  through. Set a date of birth under 18 and press Next: the step must refuse
  with a sentence, not a code.
- **The role gate is a door, not a hidden tile.** On a handset whose session
  lacks `review_submissions` the screening tile is still on the grid, with its
  Supervisor badge, and opening it lands on "For supervisors". A handset that
  has never stored permissions must still reach the form — the gate fails open.

- **Re-verify on device after ANY document or constant change.** The first Phase 7
  hardware pass went stale within a day: the APK predated three scoring fixes and
  the published MOB-09 document changed after the runs (`school_status` became
  `select_multi` + tiles, a different control from the dropdown the device had
  rendered). A green on-device result is a claim about the code that was
  installed, not about the code that ships.
- **Weight-set version.** With no reference sync yet, a scored assessment must
  still stamp `weightset_version: 1`. Then pull reference data and confirm a
  *resumed* draft keeps the version it was scored under rather than jumping.

### Phase 9 — Monitoring tools
- **Physical phone camera**: attendance-sheet photo → encrypted file → sha256 in media_index → upload queue.
- Stale `row_version` fixture: edit a tracker row also changed server-side → needs_attention re-apply flow (no silent merge).

### Phase 10 — Campaign capture
- **Physical phone, one hand, while walking**: CounterStepper 72 dp targets + haptic ticks; swipe-advance.
- Cross-check arithmetic: immunized > U5 in a household, vials used+returned > received → blocked with plain-language message.
- REP-06/07 tiles hidden without an approved DIP day.

### Phase 11 — Media & device care
- Storage-fill script to 80% (banner) and 100% (**new media blocked, forms never**); one-tap prune.
- Kill mid-upload → the sheet is **retried from step 1 with a fresh signed URL**, not
  resumed. Chunked upload was re-scoped out on 2026-08-03 (D18: multipart parts must
  be ≥5 MiB, so a ~200 KB sheet is one part and resumability is unobtainable at these
  sizes). What to check is that the retry happens, that it does not create a **second**
  parked sheet, and that a killed upload never blocks the form outbox behind it.
- Wi-Fi vs cellular preference (phone with SIM); charging-state preference via
  `dumpsys battery set ac on|off`.
- Camera path end to end: `bash tool/durability/attendance_photo.sh` (needs a real
  handset — the OEM camera app is the part no emulator exercises honestly).

### Phase 12 — Hardening & release
- **Low-end reference device**: cold start ≤ 3 s, 60 fps at 1k communities, battery ≤ 2%/day (`adb shell dumpsys batterystats`, or Battery Historian).
- TalkBack full sweep; touch-target + contrast audit per `docs/DESIGN_SYSTEM.md` §6.
- **Native Hausa reviewer** — release gate.
- Multi-OEM background-sync survival: Tecno/Infinix/Samsung A-series at minimum.
- APK size **per ABI** — the artifact a handset installs, not the 3-ABI fat
  APK the gate weighed until Phase 6. 40 MB is a target CI warns on; the
  150 MB ceiling that fails the build is a catastrophe backstop and will not
  catch bloat. **So read the actual number here** and decide whether it is
  acceptable for the connections the fleet is on — nothing automated does
  that for you (BUILD_PLAN Phase 6 note (j)).
- Licence audit; no PII in logs.
