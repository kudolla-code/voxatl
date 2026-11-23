#!/usr/bin/env bash
# One definition out of a script, from its first line to the line that closes
# it.
#
#     . "$root/tools/extract_fn.sh"
#     extract_fn tools/build-dmg.sh missing_in
#
# Two harnesses take functions out of the scripts they test and run them, so
# the rule for which text is a definition lives here once: it is read from
# `name() {` to the first line that is `}` at column 0, which is where this
# repository puts it. A definition written on one line, ending in `}`, ends
# there, which is how die and say are written.
#
# Braces are not counted. A brace inside a string would read as structure, and
# the caller sources what comes back, so an over-read would run the rest of the
# script in its shell. A name with no definition, or a file that is not there,
# prints nothing and returns 1.

extract_fn() { # extract_fn <file> <name>
    python3 - "$1" "$2" <<'PY'
import sys
try:
    lines = open(sys.argv[1]).read().splitlines()
except OSError:
    sys.exit(1)
head = sys.argv[2] + "()"

def definition(start):
    if lines[start].rstrip().endswith("}"):
        return [lines[start]]
    for end in range(start + 1, len(lines)):
        if lines[end] == "}":
            return lines[start:end + 1]
    return None

found = next((definition(i) for i, line in enumerate(lines)
              if line.startswith(head)), None)
if not found:
    sys.exit(1)
print("\n".join(found))
PY
}
