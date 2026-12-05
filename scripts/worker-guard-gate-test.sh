#!/usr/bin/env bash
# Hermetic test for roles/claude/files/scripts/worker-guard-gate.sh: a fake
# plugin root whose worker-command-guard.sh prints a marker, a fake session
# record and a scratch root, all under one mktemp dir.
set -eu

repo="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
gate="$repo/roles/claude/files/scripts/worker-guard-gate.sh"
command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
work="$(cd -P -- "$work" && pwd -P)"

home="$work/home"
guard_dir="$home/.claude/plugins/cache/planwright/planwright/9.9.9/scripts"
mkdir -p "$guard_dir"
cat >"$guard_dir/worker-command-guard.sh" <<'STUB'
#!/bin/sh
cat >/dev/null
echo GUARD-REACHED
STUB
chmod +x "$guard_dir/worker-command-guard.sh"

scratch="$work/scratch/own"
other="$work/scratch/other"
mkdir -p "$scratch/sub" "$other" "$work/real"
for f in "$scratch/a.sh" "$scratch/sub/b.sh" "$scratch/x.py" "$other/c.sh" "$work/real/d.sh"; do
    echo 'true' >"$f"
done
ln -s "$scratch/a.sh" "$scratch/link.sh"
ln -s "$work/real" "$scratch/linkdir"

record="$work/record"
printf 'policy=own-branch scratch\nscratch_root=%s\n' "$scratch" >"$record"
norecord_scratch="$work/record-noscratch"
printf 'policy=own-branch\nscratch_root=%s\n' "$scratch" >"$norecord_scratch"

passed=0 failed=0
# run <command> [env assignments...]: prints the gate's stdout.
run() {
    local cmd=$1
    shift
    jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' |
        env HOME="$home" TMPDIR="$scratch" PLANWRIGHT_WORKER_HANDLE=w \
            PLANWRIGHT_WORKER_SESSION_RECORD="$record" "$@" "$gate"
}
# check <allow|guard> <label> <command> [env assignments...]
check() {
    local want=$1 label=$2 cmd=$3 out got
    shift 3
    out=$(run "$cmd" "$@")
    case $out in
        *'"permissionDecision":"allow"'*) got=allow ;;
        *GUARD-REACHED*) got=guard ;;
        *) got="other:$out" ;;
    esac
    if [ "$got" = "$want" ]; then
        passed=$((passed + 1)); echo "  ok: $label"
    else
        failed=$((failed + 1)); echo "  FAIL: $label (wanted $want, got $got)"
    fi
}

check allow "sh own script" "sh $scratch/a.sh"
check allow "bash own script" "bash $scratch/sub/b.sh"
check allow "python3 own script" "python3 $scratch/x.py"
check allow "with args" "sh $scratch/a.sh one two-2 3.4"
check allow "NAME=value prefix" "RUN=X sh $scratch/a.sh"
check allow "two runs joined by &&" "sh $scratch/a.sh && bash $scratch/sub/b.sh"
check allow "2>&1 | tail -30" "sh $scratch/a.sh 2>&1 | tail -30"
check allow "head -n 5" "sh $scratch/a.sh | head -n 5"

check guard "another session's scratch" "sh $other/c.sh"
check guard "path with .." "sh $scratch/../other/c.sh"
check guard "symlinked file" "sh $scratch/link.sh"
check guard "file under symlinked folder" "sh $scratch/linkdir/d.sh"
check guard "double slash" "sh $scratch//a.sh"
check guard "TMPDIR not the record root" "sh $scratch/a.sh" TMPDIR="$other"
check guard "policy without scratch" "sh $scratch/a.sh" PLANWRIGHT_WORKER_SESSION_RECORD="$norecord_scratch"
check guard "no session record" "sh $scratch/a.sh" PLANWRIGHT_WORKER_SESSION_RECORD=
check guard "PATH= prefix" "PATH=/tmp sh $scratch/a.sh"
check guard "BASH_ENV= prefix" "BASH_ENV=$scratch/a.sh sh $scratch/a.sh"
check guard "LD_PRELOAD= prefix" "LD_PRELOAD=x sh $scratch/a.sh"
check guard "; separator" "sh $scratch/a.sh; sh $scratch/a.sh"
check guard "sh -c" "sh -c $scratch/a.sh"
check guard "redirect to a file" "sh $scratch/a.sh > $scratch/out"
check guard "missing file" "sh $scratch/nope.sh"
check guard "&& without spaces" "sh $scratch/a.sh&&sh $scratch/a.sh"
check guard "head with a pipe chain" "sh $scratch/a.sh | head -3 | head -2"

# A payload that is not JSON falls through to the guard.
out=$(printf 'not json' |
    env HOME="$home" TMPDIR="$scratch" PLANWRIGHT_WORKER_HANDLE=w         PLANWRIGHT_WORKER_SESSION_RECORD="$record" "$gate")
case $out in
    *GUARD-REACHED*) passed=$((passed + 1)); echo "  ok: malformed payload" ;;
    *) failed=$((failed + 1)); echo "  FAIL: malformed payload, output: $out" ;;
esac

# Outside a worker: exits 0 with no output.
out=$(jq -cn --arg c "sh $scratch/a.sh" '{tool_name:"Bash",tool_input:{command:$c}}' |
    env -u PLANWRIGHT_WORKER_HANDLE HOME="$home" TMPDIR="$scratch" \
        PLANWRIGHT_WORKER_SESSION_RECORD="$record" "$gate")
if [ -z "$out" ]; then
    passed=$((passed + 1)); echo "  ok: no worker handle, no output"
else
    failed=$((failed + 1)); echo "  FAIL: no worker handle, output: $out"
fi

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
