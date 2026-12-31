#!/usr/bin/env bash
# Merges the tracked Claude settings into the live ~/.claude/settings.json.
#
# Non-hook keys merge with jq's `*`, as before. Hook arrays do NOT: jq's `*`
# replaces them, so declaring an event wiped whatever else installed hooks
# there (an MDM, another tool). Instead each declared event is rebuilt as
# "foreign entries kept, ours replaced", where ours means an entry invoking
# $HOME/.claude/scripts/. Declaring an empty array therefore still removes our
# hooks from that event without touching anyone else's.
#
# An allow or deny rule whose pattern opens with $HOME/ is written expanded,
# because Claude Code matches a Bash rule against the literal command and never
# expands it; the tracked file stays free of any one machine's home path.
#
# permissions.allow and permissions.deny are a union, not a replacement: the
# tracked rules first, then the optional fragment's (a machine-local file
# rendered from 1Password for settings that must not be committed), then any the
# live file alone carries, each rule once. So a rule Claude Code or a person
# added survives, and a rule dropped from the tracked file or the fragment stays
# in a live one until deleted there by hand.
#
# autoMode.environment is a replacement: the fragment's list becomes the live
# one, and every other key under the live autoMode stays. A fragment without the
# list, or with an empty one, leaves the live autoMode alone, so no fragment can
# clear it. While the fragment holds a list, deleting the live one only brings it
# back on the next run.
#
# The fragment holds only the lists named above, of non-blank strings. A missing,
# empty or whitespace-only fragment adds nothing; anything else that is not a
# valid fragment (a dangling symlink included) is refused, so remove it and
# rerun the playbook to render it afresh.
#
# Prints OK, or CHANGED after writing.
# Usage: claude-settings-merge.sh <live> <tracked> [<fragment>]
set -euo pipefail

live="${1:?live settings path required}"
managed="${2:?tracked settings path required}"
fragment="${3:-}"

[ -f "$managed" ] || { echo "FAILED: tracked settings not found: $managed" >&2; exit 1; }
if [ ! -e "$live" ]; then
    mkdir -p "$(dirname "$live")"
    printf '{}\n' >"$live"
fi
jq -e -s 'length == 1 and (.[0] | type == "object")' "$live" >/dev/null 2>&1 || { echo "FAILED: live settings is not valid JSON (one object is required): $live" >&2; exit 2; }
jq -e -s 'length == 1 and (.[0] | type == "object")' "$managed" >/dev/null 2>&1 || { echo "FAILED: tracked settings is not valid JSON (one object is required): $managed" >&2; exit 3; }
frag_json='{}'
if [ -n "$fragment" ] && { [ -e "$fragment" ] || [ -L "$fragment" ]; }; then
    # Read once, so what is validated is what is used.
    frag_raw=$(cat -- "$fragment") || { echo "FAILED: settings fragment is unreadable: $fragment" >&2; exit 4; }
    if [[ "$frag_raw" =~ [^[:space:]] ]]; then
        # The merge below reads only these lists, so any other key would be
        # ignored unseen. Refusing it also keeps autoMode.allow or
        # autoMode.soft_deny, which could loosen auto mode, out if the merge
        # ever reads more.
        printf '%s' "$frag_raw" | jq -e -s '
          def valid_lists($k; $allowed):
            (if has($k) then .[$k] else {} end) | type == "object" and (keys - $allowed == [])
            and all(.[]; type == "array" and all(.[]; type == "string" and test("\\S")));
          length == 1 and (.[0] | type == "object" and (keys - ["permissions", "autoMode"] == [])
          and valid_lists("permissions"; ["allow", "deny"]) and valid_lists("autoMode"; ["environment"]))
        ' >/dev/null 2>&1 \
            || { echo "FAILED: settings fragment must hold only permissions.allow, permissions.deny and autoMode.environment, each a list of non-blank strings: $fragment" >&2; exit 4; }
        frag_json=$(printf '%s' "$frag_raw" | jq -c .)
    fi
fi

# Handed to jq as a file, not an argument, so the rules stay out of the process list.
# One trap covers both temp files: the fragment copy handed to jq and, later,
# the live file's replacement (tmp stays empty until then).
tmp=
frag_file=
trap '[ -z "$frag_file" ] || rm -f "$frag_file"; [ -z "$tmp" ] || rm -f "$tmp"' EXIT
frag_file=$(mktemp) || { echo "FAILED: could not create a temporary file" >&2; exit 5; }
printf '%s\n' "$frag_json" >"$frag_file" || { echo "FAILED: could not write a temporary file: $frag_file" >&2; exit 5; }

jq -e --slurpfile f "$frag_file" '
  (($f[0].autoMode.environment // []) | length) == 0 or (.autoMode | type == "object" or type == "null")
' "$live" >/dev/null || { echo "FAILED: autoMode in the live settings is not an object: $live" >&2; exit 2; }

# $HOME is passed in to expand $HOME/ in permission rules, and because a hook
# command may be recorded either as the literal "$HOME/..." the tracked file
# uses or already expanded; missing the expanded form would treat our own entry
# as foreign and then duplicate it.
updated=$(jq -n --slurpfile l "$live" --slurpfile m "$managed" --slurpfile f "$frag_file" --arg home "$HOME" '
  def owned:
    (.command // "") as $c
    | ($c | startswith("$HOME/.claude/scripts/"))
      or ($c | startswith($home + "/.claude/scripts/"));
  def strip_ours: (.hooks // []) | map(select(owned | not));
  def expand_home:
    map(if type == "string" and test("^[A-Za-z_]+\\(\\$HOME/")
        then sub("\\(\\$HOME/"; "(" + $home + "/")
        else . end);
  # First occurrence wins, so the order is stable across runs.
  def union_rules: reduce .[] as $r ([]; if any(.[]; . == $r) then . else . + [$r] end);
  def rules($s; $k): ($s.permissions[$k]? // []) | if type == "array" then . else [] end;
  ($l[0]) as $live | ($m[0]) as $mgd
  | ($live.hooks // {}) as $lh
  | ($mgd.hooks  // {}) as $mh
  | ($live * $mgd)
  | .hooks = (
      reduce ((($lh | keys_unsorted) + ($mh | keys_unsorted)) | unique)[] as $k ({};
        .[$k] = (
          if ($mh | has($k))
          then (
            ($lh[$k] // [])
            | map(.hooks = strip_ours | select((.hooks // []) | length > 0))
          ) + ($mh[$k])
          else $lh[$k]
          end
        )
      )
    )
  | reduce ("allow", "deny") as $k (.;
      (rules($mgd; $k) + rules($f[0]; $k) + rules($live; $k) | expand_home) as $all
      | if ($all | length) > 0 then .permissions[$k] = ($all | union_rules) else . end)
  | ($f[0].autoMode.environment // []) as $environment
  | if ($environment | length) > 0 then .autoMode.environment = $environment else . end
')

if [ "$(cat "$live")" = "$updated" ]; then
    echo OK
else
    tmp=$(mktemp "${live}.XXXXXX") || { echo "FAILED: could not create a temporary file beside $live" >&2; exit 5; }
    printf '%s\n' "$updated" >"$tmp"
    # 0600 asserted, not inherited: this file carries an `env` block, and mktemp
    # would hand its own 0600 to the result silently anyway.
    chmod 600 "$tmp"
    mv "$tmp" "$live"
    echo CHANGED
fi
