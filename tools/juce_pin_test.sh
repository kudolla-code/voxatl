#!/usr/bin/env bash
# tools/juce_pin.sh, held to the pin native/bootstrap.sh holds.
#
#     bash tools/juce_pin_test.sh        (exit 0 = every check passed)
#
# The key three jobs cache JUCE under is only worth anything if it is the pin
# bootstrap.sh refuses the clone without: the same commit, read from the same
# file, by one program rather than a sed in each workflow. A bump that moved the
# tag and left the commit behind, or an extraction that read nothing and wrote
# `juce-` as the key, restores a tree the build then refuses — or hands every
# pin the same cache entry, which nothing in a run would show.
#
# The oracle is python's reading of the file, not this suite's: two readers that
# share a parser would agree on a wrong answer.
set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
checks=0
failures=0
ok()   { checks=$((checks + 1)); printf 'ok    %s\n' "$1"; }
fail() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL  %s\n' "$1"; }
summary() { printf '\njuce_pin  %d checks, %d failures\n' "$checks" "$failures"; }

work="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/voxatl-juce-pin.XXXXXX")" && pwd -P)"
trap 'rm -rf "$work"' EXIT

pin() { bash "$root/tools/juce_pin.sh" "$@"; }

# What bootstrap.sh assigns, by a reader that shares no code with the tool.
oracle() { # oracle <variable>
    python3 - "$root/native/bootstrap.sh" "$1" <<'PY'
import re, sys

text = open(sys.argv[1]).read()
found = re.findall(r'^' + sys.argv[2] + r'="(.*)"$', text, re.M)
print(found[0] if len(found) == 1 else "no single line")
PY
}

commit="$(oracle juce_commit)"
tag="$(oracle juce_tag)"

if [ "$(pin)" = "$commit" ] && [ "$(pin)" != "no single line" ]; then
    ok "the key the three jobs cache on is the commit bootstrap.sh demands of the clone"
else
    fail "juce_pin.sh prints '$(pin)' where bootstrap.sh demands '$commit'"
fi
if [ "$(pin --tag)" = "$tag" ]; then
    ok "the tag it reads is the one bootstrap.sh fetches"
else
    fail "juce_pin.sh --tag prints '$(pin --tag)' where bootstrap.sh fetches '$tag'"
fi

# A bump is what this is for: both lines move, and the key the three jobs share
# moves with them. Nothing here needs a runner, a network or a JUCE checkout.
bumped="0123456789abcdef0123456789abcdef01234567"
sed -e 's/^juce_tag=".*"$/juce_tag="9.9.9"/' \
    -e "s/^juce_commit=\".*\"\$/juce_commit=\"$bumped\"/" \
    "$root/native/bootstrap.sh" > "$work/bumped.sh"
if [ "$(pin "$work/bumped.sh")" = "$bumped" ] \
    && [ "$(pin --tag "$work/bumped.sh")" = 9.9.9 ] \
    && [ "juce-$bumped" != "juce-$commit" ]; then
    ok "a bump in bootstrap.sh moves both the tag and the key, with no other edit"
else
    fail "a bumped pin read as '$(pin "$work/bumped.sh")' and '$(pin --tag "$work/bumped.sh")': a key outlives its pin"
fi

# The refusals: each is a key that would otherwise be written and never miss.
refuses() { # refuses <label> <file> <words the message must carry>
    local out rc=0
    out="$(pin "$2" 2>&1)" || rc=$?
    if [ "$rc" = 1 ]; then ok "$1 is refused"
    else fail "$1 is not refused (exit $rc, '$out')"; fi
    if printf '%s' "$out" | grep -qF -- "$3"; then ok "$1 says why"
    else fail "$1 says why (no \"$3\" in '$out')"; fi
}

printf 'juce_tag="8.0.4"\n' > "$work/no-pin.sh"
refuses "a file with no pin line" "$work/no-pin.sh" "carries 0 juce_commit= lines"

printf 'juce_commit="%s"\njuce_commit="%s"\n' "$commit" "$bumped" > "$work/two-pin.sh"
refuses "a file with two pin lines" "$work/two-pin.sh" "carries 2 juce_commit= lines"

printf 'juce_commit="51d11a2"\njuce_tag="8.0.4"\n' > "$work/short.sh"
refuses "a pin that is not a commit" "$work/short.sh" "not a 40-hex commit"

refuses "a file that is not there" "$work/absent.sh" "no such file"

# `--verify` asks upstream whether the tag still points at the pin, which is the
# question that costs a packaging run to answer the other way. A local repository
# stands in for github here: the mode takes `--remote`, so the answer is tested
# without network, and the network is only where a person points it.
if ! command -v git >/dev/null 2>&1; then
    fail "git is needed to build the remote fixture, and is not on PATH"
else
    remote="$work/remote"
    git -c init.defaultBranch=main init -q "$remote"
    git -C "$remote" -c user.name=test -c user.email=test@example.com \
        commit -q --allow-empty -m "the commit the tag points at"
    git -C "$remote" tag 8.0.4
    at_tag="$(git -C "$remote" rev-parse HEAD)"

    printf 'juce_tag="8.0.4"\njuce_commit="%s"\n' "$at_tag" > "$work/at-tag.sh"
    out="$(pin --verify --remote "$remote" "$work/at-tag.sh" 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && printf '%s' "$out" | grep -qF "tag 8.0.4 is $at_tag"; then
        ok "a tag that still points at the pinned commit verifies against a remote"
    else
        fail "a tag at the pinned commit gave exit $rc: $out"
    fi

    printf 'juce_tag="8.0.4"\njuce_commit="0123456789abcdef0123456789abcdef01234567"\n' \
        > "$work/moved.sh"
    out="$(pin --verify --remote "$remote" "$work/moved.sh" 2>&1)"; rc=$?
    if [ "$rc" != 0 ] && printf '%s' "$out" | grep -qF "not the pinned 0123456789abcdef0123456789abcdef01234567"; then
        ok "a tag that moved off the pinned commit is refused, naming both commits"
    else
        fail "a moved tag gave exit $rc: $out"
    fi

    # JUCE tags 8.0.4 lightweight, so the peeled branch would otherwise never run:
    # an annotated tag answers with its tag object first, whose sha is not the
    # commit, and reading it without peeling would refuse every annotated pin.
    git -C "$remote" -c user.name=test -c user.email=test@example.com \
        commit -q --allow-empty -m "a second commit"
    git -C "$remote" -c user.name=test -c user.email=test@example.com \
        tag -a 8.0.5 -m "annotated upstream"
    annotated="$(git -C "$remote" rev-parse HEAD)"
    tag_object="$(git -C "$remote" rev-parse refs/tags/8.0.5)"
    printf 'juce_tag="8.0.5"\njuce_commit="%s"\n' "$annotated" > "$work/annotated.sh"
    out="$(pin --verify --remote "$remote" "$work/annotated.sh" 2>&1)"; rc=$?
    if [ "$rc" = 0 ] && [ "$tag_object" != "$annotated" ] \
       && printf '%s' "$out" | grep -qF "is $annotated"; then
        ok "an annotated tag is read through to its commit, not taken at its tag object"
    else
        fail "an annotated tag gave exit $rc: $out"
    fi

    printf 'juce_tag="9.9.9"\njuce_commit="%s"\n' "$at_tag" > "$work/no-tag.sh"
    out="$(pin --verify --remote "$remote" "$work/no-tag.sh" 2>&1)"; rc=$?
    if [ "$rc" != 0 ] && printf '%s' "$out" | grep -qF "has no tag 9.9.9"; then
        ok "a tag the remote does not have is refused, rather than read as a missing pin"
    else
        fail "an absent tag gave exit $rc: $out"
    fi
fi

# One home: every job whose cache key is this pin reads it from the tool, and
# none keeps its own extraction beside it — the state that let the three drift.
keyed=0
elsewhere=""
for wf in "$root"/.github/workflows/*.yml; do
    grep -qF 'steps.juce.outputs.commit' "$wf" || continue
    keyed=$((keyed + 1))
    grep -qF 'bash tools/juce_pin.sh' "$wf" \
        || elsewhere="$elsewhere $(basename "$wf") keys on it without reading it;"
    grep -q 'juce_commit' "$wf" \
        && elsewhere="$elsewhere $(basename "$wf") carries its own extraction;"
done
if [ "$keyed" -eq 0 ]; then
    fail "no workflow keys a cache on the pin: the scan is not looking where the keys are"
elif [ -n "$elsewhere" ]; then
    fail "workflows key on the pin and read it elsewhere:$elsewhere one pin, one reader"
else
    ok "the $keyed jobs caching JUCE read the pin from tools/juce_pin.sh and none extracts it itself"
fi

summary
[ "$failures" -eq 0 ]
