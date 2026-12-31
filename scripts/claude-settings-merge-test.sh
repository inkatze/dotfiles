#!/usr/bin/env bash
# Fixture suite for claude-settings-merge.sh. The case that matters is
# foreign-hook survival: the old `jq -s '.[0] * .[1]'` replaced hook arrays,
# so any event this repo declared wiped hooks another tool had installed.
set -uo pipefail

here="$(cd -- "$(dirname "$0")" && pwd -P)"
merge="$here/claude-settings-merge.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fails=0

# GNU stat first: its -f is --file-system, so it "succeeds" on a format string
# and never falls through to BSD's -f. BSD has no -c, so it errors and does.
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

ok()   { printf 'ok[%s]: %s\n' "$1" "$2"; }
fail() { printf 'FAIL[%s]: %s\n' "$1" "$2"; fails=$((fails + 1)); }

run() { # run <live-json> <managed-json> -> writes $work/live.json, echoes status
    printf '%s\n' "$1" >"$work/live.json"
    printf '%s\n' "$2" >"$work/managed.json"
    "$merge" "$work/live.json" "$work/managed.json"
}

FOREIGN='{"hooks":{"PreToolUse":[{"matcher":"","hooks":[{"type":"command","command":"/opt/vendor/agent hook"}]}]}}'
MINE='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"$HOME/.claude/scripts/path-guard.sh"}]}]}}'

# 1. a foreign hook on a declared event survives
run "$FOREIGN" "$MINE" >/dev/null
n=$(jq '[.hooks.PreToolUse[].hooks[].command] | length' "$work/live.json")
if [ "$n" = 2 ] && jq -e '[.hooks.PreToolUse[].hooks[].command] | index("/opt/vendor/agent hook")' "$work/live.json" >/dev/null; then
    ok foreign-survives "both the vendor hook and ours are present"
else
    fail foreign-survives "expected 2 commands including the vendor one, got $n"
fi

# 2. an empty declared array removes ours and keeps theirs
BOTH=$(cat "$work/live.json")
run "$BOTH" '{"hooks":{"PreToolUse":[]}}' >/dev/null
if [ "$(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$work/live.json")" = '["/opt/vendor/agent hook"]' ]; then
    ok empty-removes-only-ours "[] dropped ours, kept the vendor hook"
else
    fail empty-removes-only-ours "got $(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$work/live.json")"
fi

# 3. a foreign hook sharing a matcher group with ours survives, only the
#    owned entry is stripped from that group
SHARED_GROUP='{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"$HOME/.claude/scripts/path-guard.sh"},{"type":"command","command":"/opt/vendor/agent hook"}]}]}}'
run "$SHARED_GROUP" "$MINE" >/dev/null
if [ "$(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$work/live.json")" = '["/opt/vendor/agent hook","$HOME/.claude/scripts/path-guard.sh"]' ]; then
    ok shared-group-survives "foreign entry in a shared matcher group is not dropped with ours"
else
    fail shared-group-survives "got $(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$work/live.json")"
fi

# 3b. our own hook recorded with an expanded $HOME is still recognised as ours,
#     rather than kept as foreign and then duplicated by the tracked copy
EXPANDED="{\"hooks\":{\"PreToolUse\":[{\"matcher\":\"Bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"$HOME/.claude/scripts/path-guard.sh\"}]}]}}"
run "$EXPANDED" "$MINE" >/dev/null
if [ "$(jq '[.hooks.PreToolUse[].hooks[].command] | length' "$work/live.json")" = 1 ]; then
    ok expanded-home-owned "an expanded-path copy of our hook is not duplicated"
else
    fail expanded-home-owned "got $(jq -c '[.hooks.PreToolUse[].hooks[].command]' "$work/live.json")"
fi

# 3c. the live file's mode is asserted, not inherited from whatever wrote it
printf '%s\n' '{}' >"$work/live.json"
printf '%s\n' "$MINE" >"$work/managed.json"
chmod 644 "$work/live.json"
"$merge" "$work/live.json" "$work/managed.json" >/dev/null
if [ "$(file_mode "$work/live.json")" = 600 ]; then
    ok mode-asserted "settings file left at 0600"
else
    fail mode-asserted "mode is $(file_mode "$work/live.json")"
fi

# 4. an undeclared event is left completely alone
run '{"hooks":{"PostToolUseFailure":[{"matcher":"","hooks":[{"type":"command","command":"/opt/vendor/agent hook"}]}]}}' "$MINE" >/dev/null
if jq -e '.hooks.PostToolUseFailure[0].hooks[0].command == "/opt/vendor/agent hook"' "$work/live.json" >/dev/null; then
    ok undeclared-untouched "PostToolUseFailure survived"
else
    fail undeclared-untouched "undeclared event was modified"
fi

# 5. non-hook keys still merge with `*`, and app-owned keys survive
run '{"theme":"dark","hooks":{}}' '{"outputStyle":"compact","hooks":{}}' >/dev/null
if jq -e '.theme == "dark" and .outputStyle == "compact"' "$work/live.json" >/dev/null; then
    ok scalar-merge "app-owned theme kept, managed outputStyle applied"
else
    fail scalar-merge "scalar merge lost a key"
fi

# 5b. a statusLine written by the app's /statusline gets our command, and is
#     not mistaken for a hook: it lives outside .hooks, so `*` handles it, which
#     also means keys only the app set (padding here) survive the merge
run '{"statusLine":{"type":"command","command":"~/.claude/statusline.sh","padding":2},"hooks":{}}' \
    '{"statusLine":{"type":"command","command":"$HOME/.claude/scripts/statusline.sh"},"hooks":{}}' >/dev/null
if jq -e '.statusLine == {"type":"command","command":"$HOME/.claude/scripts/statusline.sh","padding":2}' "$work/live.json" >/dev/null; then
    ok statusline-merge "tracked statusLine command applied, app-only padding kept"
else
    fail statusline-merge "got $(jq -c '.statusLine' "$work/live.json")"
fi

# 6. idempotent: a second run reports OK and changes nothing
first=$(cat "$work/live.json")
status=$("$merge" "$work/live.json" "$work/managed.json")
if [ "$status" = OK ] && [ "$first" = "$(cat "$work/live.json")" ]; then
    ok idempotent "second run reported OK and rewrote nothing"
else
    fail idempotent "status=$status, file changed=$([ "$first" = "$(cat "$work/live.json")" ] && echo no || echo yes)"
fi

# 7. malformed live JSON refuses rather than clobbering
printf 'not json\n' >"$work/live.json"
if out=$("$merge" "$work/live.json" "$work/managed.json" 2>&1); then
    fail refuses-malformed "exited 0 on malformed live JSON"
else
    case "$out" in *"not valid JSON"*) ok refuses-malformed "refused, naming the fault" ;;
                   *) fail refuses-malformed "wrong message: $out" ;; esac
fi

# 8. malformed tracked JSON refuses rather than clobbering the live file
printf '{"hooks":{}}\n' >"$work/live.json"
printf 'not json\n' >"$work/managed.json"
before=$(cat "$work/live.json")
if out=$("$merge" "$work/live.json" "$work/managed.json" 2>&1); then
    fail refuses-malformed-tracked "exited 0 on malformed tracked JSON"
else
    case "$out" in
        *"not valid JSON"*)
            if [ "$before" = "$(cat "$work/live.json")" ]; then
                ok refuses-malformed-tracked "refused, live file untouched"
            else
                fail refuses-malformed-tracked "refused but live file was modified"
            fi
            ;;
        *) fail refuses-malformed-tracked "wrong message: $out" ;;
    esac
fi

# 9. a missing live file is created
printf '%s\n' "$MINE" >"$work/managed.json"
rm -f "$work/live.json"
if [ "$("$merge" "$work/live.json" "$work/managed.json")" = CHANGED ] && jq -e . "$work/live.json" >/dev/null; then
    ok creates-missing "absent live file was created and populated"
else
    fail creates-missing "did not create the live file"
fi

# 10. a tracked allow rule opening with $HOME/ lands expanded, since Claude
#     Code matches Bash rules against the literal command and never expands
#     it; a $HOME later in a rule is left as written, and a re-run is a no-op
ALLOW='{"permissions":{"allow":["Bash($HOME/bin/tool run:*)","Bash(echo $HOME/x:*)","Read($HOME/notes)"]}}'
printf '{}\n' >"$work/live.json"
printf '%s\n' "$ALLOW" >"$work/managed.json"
HOME=/fake/home "$merge" "$work/live.json" "$work/managed.json" >/dev/null
got=$(jq -c '.permissions.allow' "$work/live.json")
want='["Bash(/fake/home/bin/tool run:*)","Bash(echo $HOME/x:*)","Read(/fake/home/notes)"]'
if [ "$got" = "$want" ] && [ "$(HOME=/fake/home "$merge" "$work/live.json" "$work/managed.json")" = OK ]; then
    ok allow-home-expanded "leading \$HOME/ expanded, later ones kept, re-run OK"
else
    fail allow-home-expanded "got $got"
fi

# 11. permission lists are a union: tracked rules, then the fragment's, then
#     rules only the live file carries, each once and in a stable order
printf '%s\n' '{"permissions":{"allow":["Bash(ls:*)","Bash(app-added:*)","mcp__work__read"],"deny":["Bash(live-deny:*)"]}}' >"$work/live.json"
printf '%s\n' '{"permissions":{"allow":["Bash(ls:*)","Bash(git status:*)"],"deny":["Bash(rm -rf:*)"]}}' >"$work/managed.json"
printf '%s\n' '{"permissions":{"allow":["mcp__work__read","mcp__work__search"],"deny":["mcp__work__write"]}}' >"$work/fragment.json"
"$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null
got=$(jq -c '.permissions' "$work/live.json")
want='{"allow":["Bash(ls:*)","Bash(git status:*)","mcp__work__read","mcp__work__search","Bash(app-added:*)"],"deny":["Bash(rm -rf:*)","mcp__work__write","Bash(live-deny:*)"]}'
if [ "$got" = "$want" ]; then
    ok permission-union "tracked, fragment and live-only rules all kept, deduplicated"
else
    fail permission-union "got $got"
fi

# 12. a rerun with the same fragment is idempotent
first=$(cat "$work/live.json")
"$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null
status=$("$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json")
if [ "$status" = OK ] && [ "$first" = "$(cat "$work/live.json")" ]; then
    ok union-idempotent "second run with the fragment reported OK and rewrote nothing"
else
    fail union-idempotent "status=$status"
fi

# 13. a missing fragment is a no-op: the same result as passing none
printf '%s\n' '{"permissions":{"allow":["Bash(app-added:*)"]}}' >"$work/live.json"
"$merge" "$work/live.json" "$work/managed.json" >"$work/none.out"
cp "$work/live.json" "$work/none.json"
printf '%s\n' '{"permissions":{"allow":["Bash(app-added:*)"]}}' >"$work/live.json"
"$merge" "$work/live.json" "$work/managed.json" "$work/absent.json" >"$work/absent.out"
if cmp -s "$work/none.json" "$work/live.json" && cmp -s "$work/none.out" "$work/absent.out" \
    && [ "$(jq -c '.permissions.allow' "$work/live.json")" = '["Bash(ls:*)","Bash(git status:*)","Bash(app-added:*)"]' ]; then
    ok missing-fragment-noop "an absent fragment merges exactly as no fragment"
else
    fail missing-fragment-noop "got $(jq -c '.permissions' "$work/live.json")"
fi

# 14. a fragment setting another permissions key is refused, live untouched
printf '%s\n' '{"permissions":{"allow":["x"],"defaultMode":"bypassPermissions"}}' >"$work/fragment.json"
before=$(cat "$work/live.json")
if out=$("$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" 2>&1); then
    fail refuses-bad-fragment "exited 0 on a fragment setting defaultMode"
elif [ "$before" = "$(cat "$work/live.json")" ] && [[ "$out" == *"settings fragment must hold only"* ]]; then
    ok refuses-bad-fragment "refused, live file untouched"
else
    fail refuses-bad-fragment "wrong outcome: $out"
fi

# 15. an empty or whitespace-only fragment, and an empty rule list, add nothing
#     and are not refused
printf '%s\n' '{"permissions":{"allow":["Bash(app-added:*)"]}}' >"$work/live.json"
"$merge" "$work/live.json" "$work/managed.json" >/dev/null
cp "$work/live.json" "$work/baseline.json"
okc=1
for body in '' '   ' '{}' '{"permissions":{}}' '{"permissions":{"allow":[]}}'; do
    printf '%s' "$body" >"$work/fragment.json"
    if ! "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null 2>&1 \
        || ! cmp -s "$work/baseline.json" "$work/live.json"; then
        okc=0
        echo "  not a no-op: '$body'"
    fi
done
if [ "$okc" -eq 1 ]; then
    ok empty-fragment-noop "empty, blank, {} and empty-list fragments change nothing"
else
    fail empty-fragment-noop "an empty fragment was refused or changed the live file"
fi

# 16. each invalid fragment shape is refused with exit 4, live untouched
before=$(cat "$work/live.json")
okc=1
for body in 'not json' '[]' '{"hooks":{}}' '{"permissions":"x"}' '{"permissions":{"allow":"x"}}' '{"permissions":{"deny":"x"}}' '{"permissions":{"deny":[1]}}' \
    '{"permissions":{"allow":[1]}}' '{"permissions":{"allow":[""]}}' '{"permissions":{"allow":["  "]}}' \
    '{"permissions":null}' '{"permissions":false}' '{"permissions":{"allow":["a"],"defaultMode":"x"}}' \
    '{} {}' 'null' '"x"' '{"permissions":{"allow":["a"]}}{"permissions":{"deny":["b"]}}'; do
    printf '%s\n' "$body" >"$work/fragment.json"
    rc=0
    "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 4 ] || [ "$before" != "$(cat "$work/live.json")" ]; then
        okc=0
        echo "  wrong outcome (rc=$rc) for: $body"
    fi
done
if [ "$okc" -eq 1 ]; then
    ok refuses-each-bad-shape "every invalid shape exits 4 and leaves the live file alone"
else
    fail refuses-each-bad-shape "an invalid fragment was accepted or exited with the wrong status"
fi

# 17. $HOME/ is expanded in deny and in fragment rules too
printf '%s\n' '{}' >"$work/live.json"
printf '%s\n' '{"permissions":{"deny":["Bash($HOME/blocked:*)"]}}' >"$work/managed.json"
printf '%s\n' '{"permissions":{"allow":["Bash($HOME/tool:*)"]}}' >"$work/fragment.json"
HOME=/fake/home "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null
got=$(jq -c '.permissions' "$work/live.json")
again=$(HOME=/fake/home "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json")
if [ "$again" = OK ] && [ "$(jq -cS . <<<"$got")" = '{"allow":["Bash(/fake/home/tool:*)"],"deny":["Bash(/fake/home/blocked:*)"]}' ]; then
    ok home-expanded-everywhere "deny and fragment rules are written expanded"
else
    fail home-expanded-everywhere "got $got"
fi

# 18. a dangling symlink or a directory at the fragment path is refused (exit 4)
printf '%s\n' '{}' >"$work/live.json"
ln -s "$work/does-not-exist" "$work/dangling.json"
mkdir "$work/fragment-dir"
okc=1
for path in "$work/dangling.json" "$work/fragment-dir"; do
    rc=0
    "$merge" "$work/live.json" "$work/managed.json" "$path" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 4 ] && [ "$(cat "$work/live.json")" = '{}' ] || { okc=0; echo "  rc=$rc for $path"; }
done
if [ "$okc" -eq 1 ]; then
    ok unreadable-fragment-refused "a dangling symlink and a directory both exit 4"
else
    fail unreadable-fragment-refused "an unreadable fragment was not refused with status 4"
fi

# 19. with no rule anywhere, permissions is not created
printf '%s\n' '{}' >"$work/live.json"
printf '%s\n' '{}' >"$work/managed.json"
printf '%s\n' '{"permissions":{"allow":[]}}' >"$work/fragment.json"
"$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null
status=$("$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json")
if [ "$status" = OK ] && [ "$(jq -c 'has("permissions")' "$work/live.json")" = false ]; then
    ok no-rules-no-permissions "an all-empty union leaves permissions absent"
else
    fail no-rules-no-permissions "got $(jq -c . "$work/live.json")"
fi

# 20. a live or tracked file that is valid JSON but not a single object is refused
okc=1
printf '%s\n' '{}' >"$work/managed.json"
for body in '[]' 'null' '"x"' '{} {}'; do
    printf '%s\n' "$body" >"$work/live.json"
    rc=0
    "$merge" "$work/live.json" "$work/managed.json" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 2 ] && [ "$(cat "$work/live.json")" = "$body" ] || { okc=0; echo "  live '$body': rc=$rc"; }
    printf '%s\n' '{}' >"$work/live.json"
    printf '%s\n' "$body" >"$work/managed.json"
    rc=0
    "$merge" "$work/live.json" "$work/managed.json" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 3 ] && [ "$(cat "$work/live.json")" = '{}' ] || { okc=0; echo "  tracked '$body': rc=$rc"; }
    printf '%s\n' '{}' >"$work/managed.json"
done
if [ "$okc" -eq 1 ]; then
    ok refuses-non-object "non-object live and tracked files exit 2 and 3, nothing written"
else
    fail refuses-non-object "a non-object settings file was accepted or misreported"
fi

# 21. the fragment's autoMode.environment replaces the live list verbatim, and
#     every other live key stays, under autoMode and beside it; a rerun is a no-op
AUTO_LIVE='{"theme":"dark","autoMode":{"environment":["old entry"],"allow":["kept allow"],"soft_deny":["kept soft deny"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"/opt/vendor/agent hook"}]}]}}'
AUTO_LIST='["second entry","Bash($HOME/entry:*) \"quoted\"","second entry"]'
AUTO_FRAG="{\"permissions\":{\"allow\":[\"mcp__work__read\"]},\"autoMode\":{\"environment\":$AUTO_LIST}}"
printf '%s\n' "$AUTO_LIVE" >"$work/live.json"
printf '%s\n' '{}' >"$work/managed.json"
printf '%s\n' "$AUTO_FRAG" >"$work/fragment.json"
"$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null 2>&1
got=$(jq -cS . "$work/live.json")
again=$("$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" 2>&1)
want=$(jq -cS --argjson e "$AUTO_LIST" '.autoMode.environment = $e | .permissions.allow = ["mcp__work__read"]' <<<"$AUTO_LIVE")
if [ "$got" = "$want" ] && [ "$again" = OK ]; then
    ok automode-environment-replaced "the fragment's list landed, every other key stayed, re-run OK"
else
    fail automode-environment-replaced "got $got, re-run: $again"
fi
cp "$work/live.json" "$work/landed.json"

# 22. a live file whose autoMode is absent or null gets one holding only the list
okc=1
for body in '{}' '{"autoMode":null}'; do
    printf '%s\n' "$body" >"$work/live.json"
    "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null 2>&1
    got=$(jq -c '.autoMode' "$work/live.json")
    [ "$got" = "{\"environment\":$AUTO_LIST}" ] || { okc=0; echo "  got $got for live: $body"; }
done
if [ "$okc" -eq 1 ]; then
    ok automode-created "an absent or null autoMode is created with the list alone"
else
    fail automode-created "the list did not land in a live file without an autoMode"
fi

# 23. a fragment without the list, with an empty one, or no fragment at all
#     leaves the live autoMode as it is: the landed list, one with no list, none
okc=1
for start in "$(cat "$work/landed.json")" '{"autoMode":{"allow":["kept allow"]}}' '{}'; do
    before=$(jq -cS 'has("autoMode"), .autoMode' <<<"$start")
    for body in absent '' '{"permissions":{"allow":["mcp__work__read"]}}' '{"autoMode":{}}' '{"autoMode":{"environment":[]}}'; do
        printf '%s\n' "$start" >"$work/live.json"
        if [ "$body" = absent ]; then rm -f "$work/fragment.json"; else printf '%s' "$body" >"$work/fragment.json"; fi
        rc=0
        "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null 2>&1 || rc=$?
        got=$(jq -cS 'has("autoMode"), .autoMode' "$work/live.json")
        if [ "$rc" -ne 0 ] || [ "$got" != "$before" ]; then
            okc=0
            echo "  rc=$rc, autoMode went from $before to $got after: '$body'"
        fi
    done
done
if [ "$okc" -eq 1 ]; then
    ok automode-kept "no fragment, no key and an empty list all leave the live autoMode alone"
else
    fail automode-kept "a fragment without a list changed the live autoMode or was refused"
fi

# 24. any other autoMode key, and a list that is not one of non-blank strings,
#     is refused with exit 4 naming what the fragment may hold, live untouched
printf '%s\n' "$AUTO_LIVE" >"$work/live.json"
before=$(cat "$work/live.json")
okc=1
for body in '{"autoMode":{"allow":["x"]}}' '{"autoMode":{"soft_deny":[]}}' \
    '{"autoMode":{"environment":["a"],"allow":["x"]}}' '{"autoMode":{"environment":["a"],"soft_deny":["x"]}}' \
    '{"autoMode":{"environment":["a"],"other":["x"]}}' '{"autoMode":{"other":["x"]}}' '{"autoMode":{"environment":["a"]},"hooks":{}}' \
    '{"autoMode":null}' '{"autoMode":false}' '{"autoMode":["a"]}' '{"autoMode":"x"}' \
    '{"autoMode":{"environment":null}}' '{"autoMode":{"environment":false}}' '{"autoMode":{"environment":"a"}}' \
    '{"autoMode":{"environment":{"a":"b"}}}' '{"autoMode":{"environment":[1]}}' '{"autoMode":{"environment":["a",""]}}' \
    '{"autoMode":{"environment":["  "]}}' '{"autoMode":{"environment":[["a"]]}}' \
    '{"permissions":{"allow":["a"],"environment":["b"]}}'; do
    printf '%s\n' "$body" >"$work/fragment.json"
    rc=0
    out=$("$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" 2>&1) || rc=$?
    if [ "$rc" -ne 4 ] || [ "$before" != "$(cat "$work/live.json")" ] || [[ "$out" != *"autoMode.environment"* ]]; then
        okc=0
        echo "  wrong outcome (rc=$rc, $out) for: $body"
    fi
done
if [ "$okc" -eq 1 ]; then
    ok automode-refusals "every other autoMode key and every malformed list exits 4, live untouched"
else
    fail automode-refusals "a fragment holding anything but the list was accepted or misreported"
fi

# 25. a live autoMode that is not an object cannot take the list: exit 2 naming
#     the file and the key, live untouched; with no list to add it is left alone
okc=1
for body in '{"autoMode":"x"}' '{"autoMode":["x"]}' '{"autoMode":false}' '{"autoMode":1}'; do
    printf '%s\n' "$body" >"$work/live.json"
    printf '%s\n' "$AUTO_FRAG" >"$work/fragment.json"
    rc=0
    out=$("$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" 2>&1) || rc=$?
    if [ "$rc" -ne 2 ] || [ "$(cat "$work/live.json")" != "$body" ] \
        || [[ "$out" != "FAILED: autoMode in the live settings is not an object: $work/live.json" ]]; then
        okc=0
        echo "  wrong outcome (rc=$rc, $out) for live: $body"
    fi
    printf '%s\n' '{"autoMode":{"environment":[]}}' >"$work/fragment.json"
    if ! "$merge" "$work/live.json" "$work/managed.json" "$work/fragment.json" >/dev/null 2>&1 \
        || [ "$(jq -c '.autoMode' "$work/live.json")" != "$(jq -c '.autoMode' <<<"$body")" ]; then
        okc=0
        echo "  an empty list was not a no-op for live: $body"
    fi
done
if [ "$okc" -eq 1 ]; then
    ok automode-not-object "a live autoMode of the wrong type is refused by name, nothing written"
else
    fail automode-not-object "a live autoMode of the wrong type was misreported or changed"
fi

if [ "$fails" -ne 0 ]; then
    printf 'claude-settings-merge-test: %d assertion(s) failed\n' "$fails"
    exit 1
fi
printf 'claude-settings-merge-test: all assertions hold\n'
