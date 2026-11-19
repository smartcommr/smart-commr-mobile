#!/usr/bin/env python3
"""The MOB-09 priority-ranking rows out of a uiautomator dump.

Prints one tab-separated line per row, ordered by rank:

    rank<TAB>sector<TAB>y-centre<TAB>right-edge

A ranking row arrives as **one merged node** whose label is the rank badge and
the sector name joined by a newline — ``content-desc="1&#10;WASH"`` — because
Flutter merges the row's semantics into a single node and ``uiautomator``
escapes the newline (see ``find_node.py`` for the same wrinkle). Two consequences
this exists to handle:

* Matching a bare sector name ("WASH") finds nothing in a ranking row. It *does*
  match the score bar higher up the same screen, which is the trap: a script
  looking for sector names by label silently measures the bars instead of the
  list, and the bars never reorder.
* The rank is therefore available directly, so the displayed order is read
  rather than inferred from y-coordinates.

Only rows currently **built** appear, so at real phone height expect the first
two or three rather than all five — enough to drag the second above the first,
which is what the scenario needs.

    python3 rank_rows.py /tmp/commr_ui_dump.xml
"""

import re
import sys

_NODE = re.compile(r'<node\b[^>]*>')
_DESC = re.compile(r'content-desc="([^"]*)"')
_BOUNDS = re.compile(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"')
# "1\nWASH" — a rank badge and a sector name, nothing else.
_ROW = re.compile(r'(\d+)\n(.+)', re.DOTALL)


def rows(xml: str):
    found = []
    for tag in _NODE.findall(xml):
        desc = _DESC.search(tag)
        bounds = _BOUNDS.search(tag)
        if not desc or not bounds:
            continue
        label = desc.group(1).replace('&#10;', '\n')
        match = _ROW.fullmatch(label)
        if not match:
            continue
        _, y1, x2, y2 = (int(g) for g in bounds.groups())
        found.append((
            int(match.group(1)),
            match.group(2).strip(),
            (y1 + y2) // 2,
            x2,
        ))
    return sorted(found)


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    with open(sys.argv[1], encoding='utf-8') as handle:
        for rank, sector, y, right in rows(handle.read()):
            print(f'{rank}\t{sector}\t{y}\t{right}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
