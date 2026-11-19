# Pilot checklist — SMART CoMM-R mobile

BUILD_PLAN task 12.7 (M-NFR-003, P-QA-4). Two things: the gates that must be
green before handsets go out, and the protocol for measuring **≥ 90% unaided task
success** once they do.

---

## Part 1 — Release gates

Green means *verified*, not *believed*. Where a gate is not met, it says so.

| Gate | How it is checked | State |
|---|---|---|
| Analyze + tests | `flutter analyze --fatal-infos`, `flutter test` | ✅ 589 tests |
| ARB parity | CI step | ✅ 435/435 |
| Licence audit | `python3 tool/licence_audit.py` | ✅ 112 shipping packages, all permissive |
| Accessibility sweep | `flutter test test/widgets/accessibility_test.dart` | ✅ 18 screens, 3 guidelines |
| Hausa layout | `flutter test test/widgets/hausa_layout_test.dart` | ✅ (test-font limit: see `docs/l10n/README.md`) |
| **Release APK starts** | install and launch a `--release` build | ✅ — and it did **not** until 12.2 |
| Cold start ≤ 3 s | `cold_start_ms` on a release build | ✅ 367–607 ms on an Infinix X6837 |
| 60 fps at 1 000 communities | `integration_test/performance_test.dart --profile` | ✅ on hardware; ⚠️ 2 GB inferred, not measured |
| Soak: 0 lost, 0 duplicated | `bash tool/durability/soak.sh` | ⬜ **run it on the pilot's own handsets** |
| **Native Hausa review** | a first-language speaker completes `docs/l10n/hausa_review.csv` | ❌ **not done — blocking for a Hausa-first pilot** |
| Signing key | each organization's own; not in this repo | ⬜ see `docs/DEPLOYMENT_ANDROID.md` |

### The two that block, and what they block

**The Hausa review (12.3).** 435 app strings render in Hausa and none has been
read by a Hausa speaker; 283 option labels and 302 document strings have no Hausa
at all. A pilot with English-reading supervisors can proceed. A pilot whose
mobilizers work in Hausa is testing an interface nobody has checked, and the task
success numbers it produces will measure the translation rather than the app.

**The soak on real handsets.** `soak.sh` is written and the verdict is counted in
Postgres, but it must run on **the handsets the pilot will use**, not only on a
development phone — M-NFR-001 is a claim about a fleet, and Phase 12.2's release
crash is the standing reminder that a device-shaped difference can be total.

---

## Part 2 — The ≥ 90% unaided task success protocol (P-QA-4)

### What is being measured

**Unaided** means: the participant completes the task with the app, the handset
and whatever is printed in the workbook they already use. No trainer prompting, no
demonstration, no "try the tab at the bottom". A task where the observer speaks is
a failed task, recorded as such.

**Success** is the *outcome*, not the route. A mobilizer who reaches the right
captured record by a path nobody designed has succeeded, and the route is the most
valuable thing in the notes.

### Participants

Twelve, minimum eight. They must be **people who will actually use it**:
mobilizers and supervisors from the pilot LGAs, not colleagues. Recruit for the
range that exists in the fleet:

* at least four who work primarily in **Hausa** (and see the gate above);
* at least three who have not used a smartphone for work before;
* at least one supervisor, who has different tasks (review, org profile, schedule);
* a spread of handsets — the cheapest phone in the programme, not the newest.

Each participant sits one session, alone with one observer. No group sessions:
the first person to find the button teaches everyone else, and the number stops
meaning anything.

### The tasks

Ten, in this order. The order matters — provisioning first because it happens
once, and the capture tasks after it because they depend on it.

| # | Task | Success is |
|---|---|---|
| 1 | Set the app up on a new handset and sign in | reaches the capture grid |
| 2 | Set a PIN, then unlock the app with it | reaches the grid after a lock |
| 3 | Choose the right project | the chip names it |
| 4 | Map a community you know, offline | record queued; state/LGA/ward correct |
| 5 | Leave a capture half-finished, come back, finish it | resumes with answers intact |
| 6 | Record a stakeholder and say how influential they are | quadrant derived and visible |
| 7 | Complete a needs assessment for one community | Section H confirmed |
| 8 | Photograph an attendance sheet and hand it in | reads "Handed in" |
| 9 | Find out whether this morning's work has been sent | states it correctly from the app |
| 10 | Say what to do when the app says something could not be sent | describes fix-and-send-again |
| 11 | Come back after days offline and get the queue sent | **signs in again**, then sees the queue clear |

Tasks 4 through 8 are run **in airplane mode**, because that is the normal
condition of use and a pilot run on Wi-Fi tests a different application.

**Task 11 is the one nobody expects, and it was found by running the soak
(2026-08-04).** After a long stretch offline the session expires, and the sync
badge reads *"Sign in again to send"*. Captures are safe — they are on the
handset and nothing is lost — but **not one record leaves the phone until the
worker signs in again**, and the app is the only thing that says so, in five
words on a chip. Neither usage guide mentions it and task 10 above does not
cover it, because "could not be sent" and "will not even try until you sign in"
are different problems with different fixes. Simulate it by provisioning, going
offline long enough for the session to lapse, capturing, then reconnecting.

### Recording

One row per participant per task: `success | success with difficulty | failure`,
time taken, and *what they did before finding it*. Two free-text fields that
matter more than the score:

* **the wrong turn** — the screen they went to first. Repeated wrong turns are the
  finding; a single one is a person.
* **what they said out loud.** "Is this saved?" against a screen that has already
  saved it is a design defect with a green success mark on it.

Also record, per session: handset model, Android version, app version
(Settings → About), language the app was in, and whether a sync ever succeeded.

### The threshold, and how not to lie with it

≥ 90% unaided success **per task**, not averaged across tasks. An average hides
the shape: nine tasks at 100% and one at 20% averages to 92% and means one thing
in the app is broken. Report the per-task table and the worst task.

`success with difficulty` counts as **success** for the threshold and is where the
work is. A task at 90% success where two thirds of those were "with difficulty" is
a task to redesign, and the threshold will not tell you so.

### Before each session

* Provision the handset fresh (`docs/DEPLOYMENT_ANDROID.md`) — a device someone
  has already poked has had its evidence destroyed, which is a lesson this project
  learned from a self-healing first-run bug.
* Confirm the app version on the About screen and write it down. A pilot that
  spans a release is two pilots.
* Have the supervisor's workbook to hand, because the paper form is the thing the
  app is being compared against.

### Afterwards

Every failure becomes an entry with the participant's own words, the screen, and
the handset. Fixes are prioritized by **how many participants hit it**, not by how
easy it is to fix — the second ordering is how the easy half of a usability report
gets done and the important half does not.
