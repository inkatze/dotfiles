#!/usr/bin/env bash
# PreToolUse(Bash) gate for planwright's worker-command-guard, which
# auto-approves a dispatched fleet worker's routine commands.
#
# Blast radius is enforced by env, not by file placement: without
# PLANWRIGHT_WORKER_HANDLE (exported by the worker launcher) this exits 0 and
# defers to the normal permission flow, so a human or tower session is never
# widened. That is what makes user scope correct here — the gate's lifetime is
# per-machine, and per-project placement left every new worktree without it.
[ -n "${PLANWRIGHT_WORKER_HANDLE:-}" ] || exit 0

# Newest cached version, resolved at exec time so plugin updates need no
# regeneration step here.
root=$(ls -d "$HOME"/.claude/plugins/cache/planwright/planwright/*/ 2>/dev/null | sort -V | tail -1)
root=${root%/}
[ -x "$root/scripts/worker-command-guard.sh" ] || exit 0

payload=$(cat)

# Scratch-run arm: approves running a script from the worker's OWN scratch
# root, the operator's choice to stop prompting for them. planwright's guard
# never runs a scratch file, so this is the only place that is enforced. Known
# risk: a scratch script's contents are not inspected. Everything else falls
# through to the guard unchanged.

# Print the worker's own scratch root, or fail.
scratch_root_ok() {
  local rec=${PLANWRIGHT_WORKER_SESSION_RECORD:-} sr pol
  case $rec in /?*) ;; *) return 1 ;; esac
  [ -f "$rec" ] && [ ! -L "$rec" ] && [ -O "$rec" ] || return 1
  [ "$(grep -c '^scratch_root=' "$rec")" = 1 ] || return 1
  [ "$(grep -c '^policy=' "$rec")" = 1 ] || return 1
  pol=" $(sed -n 's/^policy=//p' "$rec") "
  case $pol in *' scratch '*) ;; *) return 1 ;; esac
  sr=$(sed -n 's/^scratch_root=//p' "$rec")
  case $sr in /?*) ;; *) return 1 ;; esac
  case $sr in *[!A-Za-z0-9._/-]* | */ | *//* | */./* | */../* | */. | */..) return 1 ;; esac
  [ "${TMPDIR:-}" = "$sr" ] || return 1
  [ -d "$sr" ] && [ ! -L "$sr" ] && [ -O "$sr" ] || return 1
  [ "$(cd -P -- "$sr" 2>/dev/null && pwd -P)" = "$sr" ] || return 1
  printf '%s' "$sr"
}

# [NAME=value ...] sh|bash|python3 <root>/<file> [word ...], the file a
# regular, non-symlinked file of this user's, reached through no symlinked
# folder.
scratch_segment_ok() {
  local sr=$1 f d i
  local -a w=()
  read -r -a w <<<"$2"
  i=0
  while [ "$i" -lt "${#w[@]}" ] && [[ ${w[i]} == *=* ]]; do
    [[ ${w[i]} =~ ^[A-Z][A-Z0-9_]*=[A-Za-z0-9._:,@%+-]*$ ]] || return 1
    case ${w[i]%%=*} in
      PATH | IFS | ENV | HOME | TMPDIR | CDPATH | SHELLOPTS | BASHOPTS | PS4 | GLOBIGNORE | BASH* | LD_* | DYLD_* | PYTHON* | PERL* | RUBY* | NODE_* | GIT_* | PLANWRIGHT_* | CLAUDE*) return 1 ;;
    esac
    i=$((i + 1))
  done
  case ${w[i]-} in sh | bash | python3) ;; *) return 1 ;; esac
  f=${w[i + 1]-}
  case $f in "$sr"/?*) ;; *) return 1 ;; esac
  case $f/ in */./* | */../* | *//*) return 1 ;; esac
  case ${f#"$sr"/} in mise | mise/* | .git | .git/* | */.git | */.git/* | .claude | .claude/* | */.claude | */.claude/*) return 1 ;; esac
  d=${f%/*}
  [ "$(cd -P -- "$d" 2>/dev/null && pwd -P)" = "$d" ] || return 1
  while [ "$d" != "$sr" ]; do
    [ -d "$d" ] && [ ! -L "$d" ] && [ -O "$d" ] || return 1
    d=${d%/*}
  done
  [ -f "$f" ] && [ ! -L "$f" ] && [ -O "$f" ] || return 1
  return 0
}

# One or more scratch-script runs joined by &&, optionally ending in 2>&1 and
# a pipe into tail or head with a count.
scratch_run_ok() {
  local tool cmd sr body seg
  local re_view='^(.*[^ ]) *\| *(tail|head) +(-n +[0-9]+|-[0-9]+)$'
  command -v jq >/dev/null 2>&1 || return 1
  tool=$(jq -r '.tool_name // empty' <<<"$payload" 2>/dev/null) || return 1
  [ "$tool" = Bash ] || return 1
  cmd=$(jq -r '.tool_input.command // empty' <<<"$payload" 2>/dev/null) || return 1
  [ -n "$cmd" ] || return 1
  case $cmd in *[!A-Za-z0-9\ ._/:=+,@%\|\&\>-]*) return 1 ;; esac
  sr=$(scratch_root_ok) || return 1
  body=$cmd
  if [[ $body =~ $re_view ]]; then body=${BASH_REMATCH[1]}; fi
  body=${body% 2>&1}
  body=${body// && /$'\n'}
  case $body in *'&'* | *'|'* | *'>'*) return 1 ;; esac
  while IFS= read -r seg; do
    scratch_segment_ok "$sr" "$seg" || return 1
  done <<<"$body"
  return 0
}

set -f
if scratch_run_ok; then
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"worker-guard-gate: a script in this worker'"'"'s own scratch root"}}'
  exit 0
fi
exec "$root/scripts/worker-command-guard.sh" <<<"$payload"
