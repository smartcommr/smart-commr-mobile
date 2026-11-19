#!/usr/bin/env python3
"""Centre coordinates of a node in a uiautomator dump whose label contains the
needle. Prints "x y", or nothing when there is no match.

Used by tool/durability/adb_lib.sh to drive the app by label instead of by
pixel offset. Three things make this less obvious than it looks:

* Flutter publishes its labels as ``content-desc``, not ``text``, and each
  node carries an empty ``text=""`` *before* it — so a single combined regex
  consumes both attributes at once and never tests the real label. Hence the
  per-node parse below.
* Multi-line labels arrive with ``&#10;`` where the newline was.
* A label often appears **twice** on one screen — a screen title and the button
  that performs it usually share their wording ("Sign in", "Send"), and tapping
  the title does nothing at all. ``--last`` and ``--below`` disambiguate without
  reintroducing pixel offsets: they still select by label, just not the first
  one found.

A fourth wrinkle applies only to text inputs. Flutter merges a field's label
into the *field's* semantics node, but `uiautomator` reports the visible label
as a separate node **above** the input — so tapping the label lands on static
text and focuses nothing, and the typed characters go nowhere. The inputs
themselves arrive as unlabelled ``android.widget.EditText`` nodes, so they are
addressed by their order on the screen: ``--nth-class EditText 0`` is the first
field. That is still structural rather than positional — it follows the widget
tree, not a pixel offset — so it survives a layout change the way a coordinate
would not.

``--input-under LABEL`` is the form-filling counterpart, and the one worth
reaching for by default: it finds the visible label and returns the first text
input *below* it. Addressing inputs by their ordinal breaks the moment a form
scrolls (the indices shift) or contains a field of a different type between two
text ones — on MOB-04's profile section, "input #1" is the numeric population
field, not the security-situation text field two rows further down, and typing a
word into it fails silently.

    python3 find_node.py "Community profile" /tmp/commr_ui_dump.xml
    python3 find_node.py --last "Sign in" /tmp/commr_ui_dump.xml
    python3 find_node.py --below 800 "Send" /tmp/commr_ui_dump.xml
    python3 find_node.py --nth-class EditText 1 /tmp/commr_ui_dump.xml
    python3 find_node.py --exact --nth 1 "Yes" /tmp/commr_ui_dump.xml

``--input-under`` matches its anchor as a **substring of any node's label**, and
that is sharper than it looks. Looking for an input under "Team" on REP-07's
campaign-day screen matches the DIP-day picker instead, because its help text reads
"Your team's approved plan for this day" — and then returns the first EditText
below *that*, which belongs to a different field entirely. The coordinates are real,
the tap lands somewhere, and an assertion built on it reports the opposite of the
truth. If the anchor is a short common word, assert on the label with ``--exact``
first and only then look for its input.

A fifth wrinkle, and the reason for ``--exact``/``--nth``. Inside a contract
``group`` — every A-G section of MOB-09 — Flutter merges the whole cluster into
**one** semantics node whose ``content-desc`` is all of its labels joined by
newlines. So an individual question inside a group is *not* addressable at all:
searching for "GBV present?" matches the node for the entire section, whose
centre is nowhere near that question, and ``--below`` it then taps some other
field's control. What *is* separately addressable is each option control, which
carries its own label — so a question inside a group is answered by the ordinal
of its control among the section's controls, taken from the published document's
field order. ``--exact`` keeps "No" from matching "Non-functional".
    python3 find_node.py --input-under "Security situation" /tmp/dump.xml
"""

import re
import sys


# XML entities in a dump attribute. `&amp;` is the one that bites: a section
# called "Community & demographics" arrives as "Community &amp; demographics", so
# a needle containing a literal "&" matches nothing at all and the caller reports
# the screen as missing the thing it is looking at.
_ENTITIES = {
    "&amp;": "&",
    "&quot;": '"',
    "&apos;": "'",
    "&lt;": "<",
    "&gt;": ">",
}


def unescape(value: str) -> str:
    for entity, char in _ENTITIES.items():
        value = value.replace(entity, char)
    return value


def _raw_attr(node: str, name: str) -> str:
    """The attribute's value, still escaped, whichever quote encloses it.

    ``uiautomator`` does not escape a ``"`` inside an attribute value — it
    switches the delimiter to ``'`` instead. So a label carrying a double quote
    (any diagnostics line, whose detail is JSON) arrives single-quoted, and a
    pattern anchored on ``"`` does not merely mis-read it: it fails to match at
    all, and the node is invisible to the whole harness. That cost a wrong
    conclusion — the Sync log was read as empty on two devices when it was full
    the entire time, because every entry's label contains JSON.
    """
    match = re.search(name + r'''=("([^"]*)"|'([^']*)')''', node)
    if not match:
        return ""
    return match.group(2) if match.group(2) is not None else match.group(3)


def attr(node: str, name: str) -> str:
    return unescape(_raw_attr(node, name).replace("&#10;", " "))


def attr_parts(node: str, name: str) -> list:
    """One label per line of an attribute, newlines intact.

    [attr] flattens ``&#10;`` to a space, which is right for substring matching
    and wrong for exact matching: a merged node's ``content-desc`` is several
    labels joined by newlines, and flattening them makes one long string that
    matches none of them exactly.
    """
    raw = _raw_attr(node, name)
    return [unescape(part) for part in raw.split("&#10;") if part.strip()]


def centre_of(node: str):
    bounds = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', node)
    if not bounds:
        return None
    x1, y1, x2, y2 = (int(v) for v in bounds.groups())
    return ((x1 + x2) // 2, (y1 + y2) // 2)


def main() -> int:
    args = sys.argv[1:]
    want_last = False
    exact = False
    nth = None
    min_y = 0
    nth_class = None
    input_under = None
    rid = None
    list_all = False

    while args and args[0].startswith("--"):
        flag = args.pop(0)
        if flag == "--last":
            want_last = True
        elif flag == "--list":
            list_all = True
        elif flag == "--rid":
            if not args:
                print("--rid needs a resource-id", file=sys.stderr)
                return 2
            rid = args.pop(0)
        elif flag == "--exact":
            exact = True
        elif flag == "--nth":
            if not args:
                print("--nth needs an index", file=sys.stderr)
                return 2
            nth = int(args.pop(0))
        elif flag == "--input-under":
            if not args:
                print("--input-under needs a label", file=sys.stderr)
                return 2
            input_under = args.pop(0).lower()
        elif flag == "--below":
            if not args:
                print("--below needs a y value", file=sys.stderr)
                return 2
            min_y = int(args.pop(0))
        elif flag == "--nth-class":
            if len(args) < 2:
                print("--nth-class needs a class and an index", file=sys.stderr)
                return 2
            nth_class = (args.pop(0), int(args.pop(0)))
        else:
            print(f"unknown flag {flag}", file=sys.stderr)
            return 2

    if input_under is not None:
        if not args:
            print(
                "usage: find_node.py --input-under LABEL DUMP_XML",
                file=sys.stderr,
            )
            return 2
        xml = open(args[0], encoding="utf-8", errors="replace").read()

        # The label may *be* the input rather than sit above it.
        #
        # `AppTextInput` merges its label into the field's semantics node
        # (fixed 2026-07-27 — before that the field reached Android unnamed and
        # was flagged NAF, so neither branch here could find it). A merged
        # field is one node that is both the label and the EditText, so it is
        # matched first and returned directly; the "label above, input below"
        # layout below still serves every widget that keeps them separate.
        for node in xml.split("<node")[1:]:
            label = f"{attr(node, 'text')} {attr(node, 'content-desc')}".lower()
            centre = centre_of(node)
            if input_under in label and centre and "EditText" in attr(
                node, "class"
            ):
                print(*centre)
                return 0

        label_y = None
        for node in xml.split("<node")[1:]:
            label = f"{attr(node, 'text')} {attr(node, 'content-desc')}".lower()
            centre = centre_of(node)
            if input_under in label and centre and "EditText" not in attr(
                node, "class"
            ):
                label_y = centre[1]
                break
        if label_y is None:
            return 1
        for node in xml.split("<node")[1:]:
            if "EditText" not in attr(node, "class"):
                continue
            centre = centre_of(node)
            if centre and centre[1] > label_y:
                print(*centre)
                return 0
        return 1

    if list_all:
        # Every labelled node on screen, for `ui_screen`.
        #
        # This lives here rather than in a shell heredoc because that heredoc was
        # a **second copy of the attribute parser**, and it never received the
        # single-quote fix `_raw_attr` documents above. So `ui_screen` was blind
        # to exactly the labels that matter most — every diagnostics entry, whose
        # detail is JSON and therefore single-quoted — and it reported a full Sync
        # log as an empty screen for the third time in this project's life
        # (Phase 11.2b). `ui_screen` is what `fail()` prints, so the bug hid the
        # evidence at the one moment it was needed.
        if not args:
            print("usage: find_node.py --list DUMP_XML", file=sys.stderr)
            return 2
        xml = open(args[0], encoding="utf-8", errors="replace").read()
        for node in xml.split("<node")[1:]:
            label = (attr(node, "text") or attr(node, "content-desc")).strip()
            cls = attr(node, "class").split(".")[-1]
            if label:
                print(f"  {cls:<12} {label[:70]}")
            elif "EditText" in cls:
                print(f"  {cls:<12} (empty text field)")
        return 0

    if rid is not None:
        # Addressing a control by `resource-id`, for the one place this harness
        # drives an app it does not own: the OEM camera the MON-04 photo intent
        # opens (Phase 11.1).
        #
        # Every other helper here matches on a *label*, because that is all a
        # Flutter dump offers — Flutter publishes no resource-ids at all, so this
        # flag is useless against our own screens and deliberately narrow. A
        # native app is the opposite: the Transsion camera's shutter, done and
        # cancel controls carry no text and no content-desc, so a label match has
        # nothing to bite on, while `shutter_button` / `done_button` /
        # `intent_action_cancel` are stable ids.
        #
        # Matched on the part after `id/`, so a caller does not have to know the
        # OEM's package name (`com.transsion.camera:id/shutter_button`).
        if not args:
            print("usage: find_node.py --rid RESOURCE_ID DUMP_XML", file=sys.stderr)
            return 2
        xml = open(args[0], encoding="utf-8", errors="replace").read()
        for node in xml.split("<node")[1:]:
            value = attr(node, "resource-id")
            if value.rsplit("/", 1)[-1] != rid:
                continue
            centre = centre_of(node)
            if centre and centre[1] >= min_y:
                print(*centre)
                return 0
        return 1

    if nth_class is not None:
        if not args:
            print(
                "usage: find_node.py --nth-class CLASS N DUMP_XML",
                file=sys.stderr,
            )
            return 2
        wanted, index = nth_class
        xml = open(args[0], encoding="utf-8", errors="replace").read()
        found = []
        for node in xml.split("<node")[1:]:
            if wanted not in attr(node, "class"):
                continue
            centre = centre_of(node)
            if centre and centre[1] >= min_y:
                found.append(centre)
        if index >= len(found):
            return 1
        print(*found[index])
        return 0

    if len(args) < 2:
        print(
            "usage: find_node.py [--last] [--below Y] NEEDLE DUMP_XML",
            file=sys.stderr,
        )
        return 2

    needle = args[0].lower()
    xml = open(args[1], encoding="utf-8", errors="replace").read()

    matches = []
    for node in xml.split("<node")[1:]:
        text = attr(node, "text")
        desc = attr(node, "content-desc")
        if exact:
            # A control's label, on its own, and nothing that merely contains
            # it. `--exact` exists because "No" is a substring of
            # "Non-functional" and of any sentence starting with "No", so the
            # substring match silently taps the wrong control — and a Yes/No
            # pair is the one place where being one row out is invisible.
            # `content-desc` often repeats the label ("Yes\nYes"), so every
            # newline-separated part is compared.
            parts = {
                part.strip().lower()
                for name in ("text", "content-desc")
                for part in attr_parts(node, name)
            }
            if needle not in parts:
                continue
        elif needle not in f"{text} {desc}".strip().lower():
            continue
        centre = centre_of(node)
        if centre is None or centre[1] < min_y:
            continue
        matches.append(centre)

    if not matches:
        return 1
    if nth is not None:
        if nth >= len(matches):
            return 1
        print(*matches[nth])
        return 0
    print(*(matches[-1] if want_last else matches[0]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
