#!/usr/bin/env bash
# Tests for scripts/op-render.sh.
#
# 1Password is stubbed with a fake `op` on PATH that prints a canned item, so
# this runs anywhere: no vault, no network, no session. Each case gets a
# throwaway HOME and PATH shim directory.

set -eu

script_dir="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
repo="$(CDPATH='' cd -- "$script_dir/.." && pwd)"
subject="$script_dir/op-render.sh"
review_tpl="$repo/roles/claude/files/skills/bot-review/bot-review.json.tpl"
sibling_tpl="$repo/roles/claude/files/skills/review-shared/sibling-repos.json.tpl"
overlay_tpl="$repo/roles/claude/files/planwright/planwright.yml.tpl"
orgs_tpl="$repo/roles/git/files/git-work-orgs.tpl"
offload_tpl="$repo/roles/osx/files/offload/authorized_keys.offload.tpl"

pass=0
fail=0
ok() { echo "  ok: $1"; pass=$((pass + 1)); }
ko() { echo "  FAIL: $1"; fail=$((fail + 1)); }

ORIG_PATH="$PATH"
unset OP_SERVICE_ACCOUNT_TOKEN DOTFILES_OP_TOKEN_FILE DOTFILES_OP_VAULT
unset DOTFILES_OP_WORK_ACCOUNT DOTFILES_OP_WORK_VAULT DOTFILES_OP_WORK_ITEM

root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT

new_sandbox() {
  sandbox="$(mktemp -d "$root/case.XXXXXX")"
  mkdir -p "$sandbox/home/.config/dotfiles" "$sandbox/bin" "$sandbox/tpl"
  export HOME="$sandbox/home"
  export PATH="$sandbox/bin:$ORIG_PATH"
  export OP_STUB_ITEM="$sandbox/item.json"
  export OP_STUB_ARGV="$sandbox/argv"
  export OP_STUB_ENV="$sandbox/env"
  unset OP_STUB_FAIL OP_STUB_FAIL_WORK OP_STUB_MKDIR OP_STUB_WORK_ITEM
  out="$HOME/.config/dotfiles/bot-review.json"
  install_fake_op
}

# `op item get <item> --vault <v> --format json --reveal` prints the canned
# item; argv and the token it was handed are recorded for the leak checks.
install_fake_op() {
  cat >"$sandbox/bin/op" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$OP_STUB_ARGV"
printf '%s\n' "${OP_SERVICE_ACCOUNT_TOKEN:-}" >>"$OP_STUB_ENV"
printf '%s\t%s\n' "${OP_SERVICE_ACCOUNT_TOKEN:-}" "$*" >>"$OP_STUB_ARGV.calls"
# Stands in for whatever else writes the output path while op is running.
[ -z "${OP_STUB_MKDIR:-}" ] || mkdir -p "$OP_STUB_MKDIR"
if [ -n "${OP_STUB_FAIL:-}" ]; then
  echo "[ERROR] stubbed op failure" >&2
  exit 1
fi
[ "$1 $2" = "item get" ] || exit 2
case " $* " in
  *" --account "*)
    if [ -n "${OP_STUB_FAIL_WORK:-}" ]; then
      echo "[ERROR] stubbed work-account failure" >&2
      exit 1
    fi
    cat "${OP_STUB_WORK_ITEM:?the work item was read with no stub for it}"
    ;;
  *) cat "$OP_STUB_ITEM" ;;
esac
FAKE
  chmod +x "$sandbox/bin/op"
}

# label=value lines on stdin -> the canned item, in op's JSON shape, at
# $OP_STUB_ITEM or the given path.
to_item() {
  jq -R -s '
    split("\n") | map(select(length > 0) | capture("^(?<label>[^=]+)=(?<value>.*)$"))
    | {id: "stub", title: "stub", fields: map({id: .label, type: "STRING", label, value})}' \
    >"${1:-$OP_STUB_ITEM}"
}
item_from() { printf '%s\n' "$@" | to_item; }

# A complete review item for the tracked template, one entry per re-request
# method the schema takes. The backslashes are the point of the regex values: they
# must land in the JSON verbatim, with no hand-escaping in the item.
full_review_fields() {
  local v
  for v in cubic copilot; do
    printf '%s\n' \
      "${v}_login_pattern=${v}-bot\\[bot\\]" \
      "${v}_reviewed_head_regex=Reviewed commit ([0-9a-f]{7,40})" \
      "${v}_finding_key_regex=<!-- key:([A-Za-z0-9]+) -->" \
      "${v}_build_id_regex=Review ID: (\\w+)" \
      "${v}_draft_policy=skips-drafts" \
      "${v}_draft_setting=the reviewer's draft toggle" \
      "${v}_opt_out_label=no-${v}" \
      "${v}_addressed_marker_format=<!-- ack:{key} -->" \
      "${v}_opt_in_label=" \
      "${v}_gating_checks=[\"${v}/review\"]" \
      "${v}_requirement_level_hint=" \
      "${v}_repo_config_path=" \
      "${v}_reply_suffix=" \
      "${v}_feedback_reaction=" \
      "${v}_errored_review_regex=" \
      "${v}_quota_refusal_regex=" \
      "${v}_request_notes="
  done
  printf '%s\n' \
    "cubic_rerequest_method=comment" \
    "cubic_rerequest_login=" \
    "cubic_rerequest_command=@reviewer review this" \
    "cubic_rerequest_incremental_command=@reviewer incremental" \
    "copilot_rerequest_method=request" \
    "copilot_rerequest_login=requester-placeholder" \
    "copilot_rerequest_command=" \
    "copilot_rerequest_incremental_command="
  printf '%s\n' \
    "pr_agent_login_pattern=github-actions\\[bot\\]" \
    "pr_agent_body_marker_regex=(?:\\A|\\n)<!-- pr-agent-run: " \
    "pr_agent_rerequest_method=comment" \
    "pr_agent_rerequest_login=" \
    "pr_agent_rerequest_command=/review" \
    "pr_agent_rerequest_incremental_command=/review -i" \
    "pr_agent_reviewed_head_regex=head=([0-9a-f]{40}) status=success" \
    "pr_agent_finding_key_regex=<!-- pr-agent-dedup: ([a-f0-9]{12}) -->" \
    "pr_agent_build_id_regex=<!-- pr-agent-run: id=([0-9.]+) " \
    "pr_agent_draft_policy=reviews-drafts" \
    "pr_agent_draft_setting=" \
    "pr_agent_opt_out_label=skip-pr-agent" \
    "pr_agent_addressed_marker_format=<!-- ack:{key} -->" \
    "pr_agent_opt_in_label=" \
    "pr_agent_gating_checks=[\"PR-Agent\"]" \
    "pr_agent_requirement_level_hint=" \
    "pr_agent_repo_config_path=" \
    "pr_agent_reply_suffix=" \
    "pr_agent_feedback_reaction=" \
    "pr_agent_errored_review_regex=" \
    "pr_agent_quota_refusal_regex=" \
    "pr_agent_request_notes=" \
    "pr_agent_repos="
}

# with_overrides <fields function> [<label=value> overrides...]
with_overrides() {
  local fields pair
  fields="$("$1")"
  shift
  for pair in "$@"; do
    fields="$(printf '%s\n' "$fields" | grep -v "^${pair%%=*}=")"$'\n'"$pair"
  done
  printf '%s\n' "$fields"
}
full_review_item() { with_overrides full_review_fields "$@" | to_item; }

run() { # run <template> <item> <output>; sets rc and log
  set +e
  log="$("$subject" "$@" 2>&1)"
  rc=$?
  set -e
}

expect_failed() { # expect_failed <label> <needle>
  if [ "$rc" -eq 0 ]; then ko "$1: exited 0 ($log)"
  elif ! grep -qF "FAILED:" <<<"$log"; then ko "$1: no FAILED: line ($log)"
  elif ! grep -qF -- "$2" <<<"$log"; then ko "$1: expected \"$2\", got: $log"
  else ok "$1"; fi
}

mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

echo "1. tracked review template renders, at 0600, regexes verbatim"
new_sandbox
full_review_item
run "$review_tpl" dotfiles-bot-review "$out"
if [ "$rc" -eq 0 ] && grep -q '^CHANGED:' <<<"$log"; then ok "prints CHANGED"; else ko "prints CHANGED ($log)"; fi
[ -f "$out" ] && [ "$(mode_of "$out")" = 600 ] && ok "mode 0600" || ko "mode 0600"
if [ "$(jq -r '.reviewers.cubic.login_pattern' "$out" 2>/dev/null)" = 'cubic-bot\[bot\]' ]; then
  ok "regex value carried verbatim"
else
  ko "regex value carried verbatim ($(jq -c '.reviewers.cubic.login_pattern' "$out" 2>&1))"
fi
[ "$(jq -r '.default' "$out")" = cubic ] && ok "default is the cubic entry" || ko "default is the cubic entry"
[ "$(jq -c '.reviewers.cubic.gating_checks' "$out")" = '["cubic/review"]' ] && ok "a json reference lands typed" || ko "a json reference lands typed"
if jq -e '.reviewers.cubic | has("opt_in_label") or (.rerequest | has("login"))' "$out" >/dev/null; then
  ko "an empty field is dropped"
else
  ok "an empty field is dropped"
fi
grep -q -- '--vault Dotfiles Service Account' "$OP_STUB_ARGV" && ok "default vault passed to op" || ko "default vault passed to op ($(cat "$OP_STUB_ARGV"))"

echo "2. an unchanged output prints OK"
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && grep -q '^OK:' <<<"$log" && ok "prints OK" || ko "prints OK ($log)"

echo "3. same content at a looser mode is tightened and reported"
chmod 644 "$out"
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && grep -q '^CHANGED:' <<<"$log" && ok "prints CHANGED" || ko "prints CHANGED ($log)"
[ "$(mode_of "$out")" = 600 ] && ok "mode back to 0600" || ko "mode back to 0600"

echo "4. a hand-written regular file is overwritten"
printf '{"default":"x","reviewers":{"x":{}}}\n' >"$out"
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && grep -q '^CHANGED:' <<<"$log" && ok "prints CHANGED" || ko "prints CHANGED ($log)"
[ "$(jq -r .version "$out")" = 1 ] && ok "rendered content replaced it" || ko "rendered content replaced it"

echo "5. a template with an unsubstituted expression fails, nothing written"
new_sandbox
full_review_item
jq '.reviewers.cubic.opt_in_label = "{{ some_other_thing }}"' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "unsubstituted expression" "unsubstituted template expression"
[ -e "$out" ] && ko "output written" || ok "output not written"

echo "6. an unsubstituted expression in a text template fails"
item_from "flight_pr_hosts=[github.com]"
printf 'flight_pr_hosts: {{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_hosts }}\nother: {{ nope }}\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/home/overlay/planwright.yml"
expect_failed "unsubstituted text expression" "unsubstituted template expression"

echo "7. a reference to a field the item lacks fails naming it"
new_sandbox
full_review_item
jq 'del(.fields[] | select(.label == "cubic_opt_out_label"))' "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "missing item field" "cubic_opt_out_label"

echo "8. a reference outside the rendered item fails"
jq '.reviewers.cubic.opt_in_label = "{{ op://Private/other/field }}"' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
full_review_item
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "foreign reference" "unsubstituted template expression"

echo "9. a rendered config missing each required field fails naming it"
for field in login_pattern reviewed_head_regex build_id_regex draft_policy opt_out_label; do
  new_sandbox
  full_review_item "cubic_$field="
  run "$review_tpl" dotfiles-bot-review "$out"
  expect_failed "missing $field" "reviewers.cubic: missing required field $field"
  [ -e "$out" ] && ko "missing $field: output written" || true
done
new_sandbox
full_review_item "copilot_rerequest_method="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "missing rerequest method" "reviewers.copilot.rerequest: missing required field method"

echo "10. the schema's value rules"
new_sandbox
full_review_item "cubic_rerequest_method=carrier-pigeon"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "unknown re-request method" "reviewers.cubic.rerequest.method: must be one of"
full_review_item "copilot_rerequest_login="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "request without login" "method request needs login"
full_review_item "cubic_rerequest_command="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "comment without command" "method comment needs command"
full_review_item "copilot_rerequest_incremental_command=@x again"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "incremental form on a non-comment method" "incremental_command applies only to method comment"
full_review_item "pr_agent_rerequest_method=label" "pr_agent_rerequest_command=" "pr_agent_rerequest_incremental_command=" "pr_agent_opt_in_label=pr-agent"
run "$review_tpl" dotfiles-bot-review "$out"
if [ "$rc" -eq 0 ] && [ "$(jq -r '.reviewers.pr_agent.rerequest.method' "$out")" = label ]; then ok "label method with an opt-in label renders"; else ko "label method with an opt-in label renders ($log)"; fi
rm -f "$out"
full_review_item "pr_agent_rerequest_method=label" "pr_agent_rerequest_command=" "pr_agent_rerequest_incremental_command="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "label method without an opt-in label" "method label needs opt_in_label"
full_review_item "pr_agent_rerequest_method=label" "pr_agent_opt_in_label=pr-agent" "pr_agent_rerequest_incremental_command=/review -i"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "incremental form on the label method" "incremental_command applies only to method comment"
full_review_item 'pr_agent_repos={"acme/widgets":{"rerequest":{"method":"label"},"opt_in_label":"bot-review"}}'
run "$review_tpl" dotfiles-bot-review "$out"
if [ "$rc" -eq 0 ] \
  && [ "$(jq -r '.reviewers.pr_agent | .rerequest.method + " " + .repos["acme/widgets"].rerequest.method' "$out")" = "comment label" ]; then
  ok "a per-repository override renders beside the entry's own method"
else ko "a per-repository override renders beside the entry's own method ($log)"; fi
rm -f "$out"
full_review_item 'pr_agent_repos={"acme/widgets":{"rerequest":{"method":"label"}}}'
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a label override without an opt-in label" "reviewers.pr_agent.repos.acme/widgets.rerequest: method label needs opt_in_label"
full_review_item
run "$review_tpl" dotfiles-bot-review "$out"
if [ "$rc" -eq 0 ] && ! jq -e '.reviewers.pr_agent | has("repos")' "$out" >/dev/null; then
  ok "an empty repos field renders no map"
else ko "an empty repos field renders no map ($log)"; fi
rm -f "$out"
full_review_item "cubic_draft_setting="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "skips-drafts without the setting" "needs draft_setting"
full_review_item "cubic_draft_policy=sometimes"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "unknown draft policy" "reviewers.cubic.draft_policy: must be one of"
full_review_item "cubic_addressed_marker_format=<!-- ack -->"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "constant marker" "must contain {key}"
full_review_item "cubic_finding_key_regex=key:(["
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "regex that does not compile" "reviewers.cubic.finding_key_regex: does not compile"
full_review_item "cubic_gating_checks={\"a\":1}"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "gating checks not a list" "gating_checks: must be an array of non-empty strings"
full_review_item "cubic_gating_checks=[not json"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "json reference that does not parse" "cubic_gating_checks does not hold valid JSON"
[ -e "$out" ] && ko "a failing render wrote output" || ok "no failing render wrote output"

echo "11. unknown or missing version refused, naming the file and the version"
new_sandbox
full_review_item
jq '.version = 2' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "unknown version" "$out: unknown version 2"
jq 'del(.version)' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "no version key" "$out: no version key"
item_from 'repos={}'
printf '{"version": "1", "repos": "{{ op://__OP_VAULT__/__OP_ITEM__/repos | json }}"}\n' >"$sandbox/tpl/sibling-repos.json.tpl"
run "$sandbox/tpl/sibling-repos.json.tpl" item "$HOME/.config/dotfiles/sibling-repos.json"
expect_failed "sibling map with an unknown version" "sibling-repos.json: unknown version \"1\""

echo "12. output path guards"
new_sandbox
full_review_item
ln -s "$sandbox/elsewhere" "$out"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "symlinked output" "is a symlink"
[ -e "$sandbox/elsewhere" ] && ko "wrote through the symlink" || ok "did not write through the symlink"
rm "$out" && mkdir "$out"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "directory at the output" "not a regular file"

echo "13. tracked sibling map template renders and is checked"
new_sandbox
sib="$HOME/.config/dotfiles/sibling-repos.json"
item_from 'repos={"acme/web":{"acme/api":"~/src/api","acme/schema":"/srv/schema"}}'
run "$sibling_tpl" dotfiles-sibling-repos "$sib"
[ "$rc" -eq 0 ] && grep -q '^CHANGED:' <<<"$log" && ok "renders" || ko "renders ($log)"
# shellcheck disable=SC2088 # the literal tilde is the value under test
[ "$(jq -r '.repos["acme/web"]["acme/api"]' "$sib" 2>/dev/null)" = '~/src/api' ] && ok "map content typed" || ko "map content typed"
[ -f "$sib" ] && [ "$(mode_of "$sib")" = 600 ] && ok "mode 0600" || ko "mode 0600"
rm -f "$sib"
item_from 'repos={"acme/web":{"acme/api":"relative/path"}}'
run "$sibling_tpl" dotfiles-sibling-repos "$sib"
expect_failed "relative clone path" "repos.acme/web.acme/api: clone path must be absolute or start with ~/"
item_from 'repos=["acme/api"]'
run "$sibling_tpl" dotfiles-sibling-repos "$sib"
expect_failed "repos not a map" "repos: must be an object"

echo "14. overlay template: no step list, renders, refuses a steps_ key"
if grep -Eq '^[[:space:]]*steps_' "$overlay_tpl"; then ko "tracked overlay template sets a steps_ key"; else ok "tracked overlay template sets no steps_ key"; fi
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
item_from 'flight_pr_hosts=[github.com/acme]' mission_control=
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && grep -q '^CHANGED:' <<<"$log" && ok "renders, creating the directory" || ko "renders ($log)"
grep -qx 'flight_pr_hosts: \[github.com/acme\]' "$ov" 2>/dev/null && ok "value substituted raw" || ko "value substituted raw"
grep -qx 'ready_guard_behind_base: conflict-only' "$ov" 2>/dev/null && ok "literal line kept verbatim" || ko "literal line kept verbatim"
grep -qx 'fleet_host_max_live_workers: 8' "$ov" 2>/dev/null && ok "host-wide live-worker bound rendered" || ko "host-wide live-worker bound rendered"
grep -qx 'worker_hook_exclude: skill-contracts-suite claude-skills-link copilot-retirement claude-steps-catalog syntax-check git-unattended-auth cubic-instructions credential-path-guard planwright-marketplace' "$ov" 2>/dev/null && ok "worker hook-exclude list rendered" || ko "worker hook-exclude list rendered"
[ -f "$ov" ] && [ "$(mode_of "$ov")" = 600 ] && ok "mode 0600" || ko "mode 0600"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -q '^OK:' <<<"$log" && ok "second run prints OK" || ko "second run prints OK ($log)"
printf 'steps_convergence: {{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_hosts }}\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/ov.yml"
expect_failed "steps_ key in the overlay" "sets steps_convergence"
printf 'nested:\n  key: {{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_hosts }}\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/ov.yml"
expect_failed "non-flat overlay" "not a flat key: value line"
item_from 'flight_pr_hosts=x' mission_control=
jq '.fields[0].value = "a\nsteps_x: b"' "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "multi-line value in a text template" "flight_pr_hosts holds a line break"
printf 'flight_pr_hosts: {{ op://__OP_VAULT__/__OP_ITEM__/nope }}\nlast: line\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/ov.yml"
expect_failed "an error on a line before the last" "the item has no field nope"

echo "14a. overlay block line: a bare reference expands to the field's lines"
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
# block_item <value>: an item whose mission_control field holds <value>, line
# breaks included, which to_item's one-line-per-field input cannot carry.
block_item() {
  item_from 'flight_pr_hosts=[a]' mission_control=
  jq --arg v "$1" '(.fields[] | select(.label == "mission_control") | .value) = $v' \
    "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
}
grep -qx '{{ op://__OP_VAULT__/__OP_ITEM__/mission_control }}' "$overlay_tpl" \
  && ok "tracked template carries the block line" || ko "tracked template carries the block line"
block_item $'mission_control_programs: [alpha, beta]\nprogram_alpha_spec_root: /src/alpha/specs\nprogram_alpha_sources: {code-state: forge:snapshot}\n'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && ok "renders a block" || ko "renders a block ($log)"
if [ "$(tail -n 3 "$ov" 2>/dev/null)" = $'mission_control_programs: [alpha, beta]\nprogram_alpha_spec_root: /src/alpha/specs\nprogram_alpha_sources: {code-state: forge:snapshot}' ]; then
  ok "each block line lands verbatim, one trailing newline trimmed"
else
  ko "each block line lands verbatim ($(tail -n 4 "$ov" 2>/dev/null))"
fi
grep -q '{{' "$ov" && ko "a reference survived in the output" || ok "no reference survives"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -q '^OK:' <<<"$log" && ok "a block renders the same twice" || ko "a block renders the same twice ($log)"
block_item $'worker_self_approval: scratch\nnotification_channel: pull\nmission_control_programs: [alpha]'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && ok "a block key the template also sets renders" || ko "a block key the template also sets renders ($log)"
if [ "$(grep -c '^worker_self_approval:' "$ov")" = 1 ] && [ "$(grep -c '^notification_channel:' "$ov")" = 1 ] \
  && grep -qx 'worker_self_approval: scratch' "$ov" && grep -qx 'notification_channel: pull' "$ov"; then
  ok "a block value replaces the template literal, once"
else
  ko "a block value replaces the template literal, once ($(grep -n '^worker_self_approval:\|^notification_channel:' "$ov"))"
fi
[ "$(grep -n '^worker_self_approval:' "$ov" | cut -d: -f1)" = "$(grep -n '^worker_self_approval:' "$overlay_tpl" | cut -d: -f1)" ] \
  && ok "the replaced key keeps the literal's position" || ko "the replaced key keeps the literal's position"
[ "$(tail -n 1 "$ov")" = 'mission_control_programs: [alpha]' ] \
  && ok "a block key with no literal stays in the block" || ko "a block key with no literal stays in the block"
block_item $'# note\nmission_control_guidance: guided\nworker_self_approval: scratch'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
if [ "$rc" -eq 0 ] && [ "$(grep -c '^mission_control_guidance:' "$ov")" = 1 ] && grep -qx 'mission_control_guidance: guided' "$ov" \
  && grep -q '^# Built by the dotfiles claude role' "$ov" && grep -qx 'ready_guard_behind_base: conflict-only' "$ov" \
  && grep -qx 'fleet_compute_host: mac' "$ov" && grep -qx '# note' "$ov"; then
  ok "a block comment line leaves the template alone; the guidance literal is replaced"
else
  ko "a block comment line leaves the template alone ($log)"
fi
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -q '^OK:' <<<"$log" && ok "a render that replaced a literal is stable on re-run" || ko "a replaced-literal render is stable ($log)"
block_item $'worker_self_approval: a\nworker_self_approval: b'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a key repeated in the block and set by the template" "sets worker_self_approval more than once"
block_item $'program_alpha_home: /x\nprogram_alpha_home: /y'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a key repeated inside a block" "sets program_alpha_home more than once"
block_item $'foo bar: x\nbar: y'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a malformed block line" "not a flat key: value line"
grep -q 'sets bar more than once' <<<"$log" && ko "a malformed line seeds no duplicate" || ok "a malformed line seeds no duplicate"
block_item $'program_alpha_home: /x\nsteps_convergence: polish'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a steps_ key inside a block" "sets steps_convergence"
block_item $'program_alpha_home: /x\n  nested: y'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "an indented line inside a block" "not a flat key: value line"
block_item $'program_alpha_home: /x\r\nother: y'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a carriage return inside a block" "mission_control holds a carriage return"
item_from 'flight_pr_hosts=[a]'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "an item without the block field" "the item has no field mission_control"
item_from 'flight_pr_hosts=x' mission_control=
jq '.fields[0].value = "a\nb: c"' "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a keyed reference still refuses a line break" "flight_pr_hosts holds a line break"
item_from 'orgs=x'
jq '.fields[0].value = "AcmeCo\nacme-labs"' "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
run "$orgs_tpl" dotfiles-git-work-orgs "$sandbox/orgs"
expect_failed "a bare reference outside the overlay still refuses a line break" "orgs holds a line break"

echo "14b. work GitHub owners: renders owner names, refuses anything else"
new_sandbox
item_from 'orgs=AcmeCo acme-labs'
run "$orgs_tpl" dotfiles-git-work-orgs "$HOME/.config/dotfiles/git-work-orgs"
[ "$rc" -eq 0 ] && grep -qx 'AcmeCo acme-labs' "$HOME/.config/dotfiles/git-work-orgs" && ok "owner names render" || ko "owner names render ($log)"
item_from 'orgs=AcmeCo bad"name'
run "$orgs_tpl" dotfiles-git-work-orgs "$sandbox/orgs"
expect_failed "a non-owner name" "is not a GitHub owner name"

echo "14c. offload authorized key: one from-restricted ed25519 key, nothing else"
new_sandbox
ssh-keygen -q -t ed25519 -N '' -C 'dotfiles offload client' -f "$sandbox/k"
ssh-keygen -q -t ed25519 -N '' -f "$sandbox/k2"
pub="$(cat "$sandbox/k.pub")"
ak="$HOME/.ssh/authorized_keys.offload"
item_from 'server_ip=192.0.2.10' "offload_client_pubkey=$pub"
run "$offload_tpl" dotfiles-lan-ssh "$ak"
[ "$rc" -eq 0 ] && grep -qxF "from=\"192.0.2.10\",restrict,pty $pub" "$ak" \
  && ok "the key renders restricted to the address" || ko "the key renders restricted to the address ($log)"
item_from 'server_ip=192.0.2.10' 'offload_client_pubkey='
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "an empty key field" "is not one from-restricted ed25519 key"
item_from 'server_ip=' "offload_client_pubkey=$pub"
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "an empty address field" "is not one from-restricted ed25519 key"
item_from 'server_ip=192.0.2.10",command="sh' "offload_client_pubkey=$pub"
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "options smuggled in through the address field" "is not one from-restricted ed25519 key"
item_from 'server_ip=192.0.2.256' "offload_client_pubkey=$pub"
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "an address octet above 255" "is not one from-restricted ed25519 key"
item_from 'server_ip=203.0.113.255' "offload_client_pubkey=$pub"
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak-edge"
[ "$rc" -eq 0 ] && ok "an octet of 255 is accepted" || ko "an octet of 255 is accepted ($log)"
item_from 'server_ip=192.0.2.10' 'offload_client_pubkey=ssh-ed25519 AAAAnotakey'
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "a key ssh-keygen cannot read" "ssh-keygen does not read the key"
# Readable by ssh-keygen, so only the shape's key type refuses it.
ssh-keygen -q -t ecdsa -N '' -f "$sandbox/k3"
item_from 'server_ip=192.0.2.10' "offload_client_pubkey=$(cat "$sandbox/k3.pub")"
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "a key of another type" "is not one from-restricted ed25519 key"
item_from 'server_ip=192.0.2.10' "offload_client_pubkey=$pub"
jq --arg two "$pub"$'\n'"$(cat "$sandbox/k2.pub")" '.fields[1].value = $two' "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
run "$offload_tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "a second key pasted into the field" "offload_client_pubkey holds a line break"
[ -e "$sandbox/ak" ] && ko "a refused key reached the output" || ok "a refused key never reaches the output"
item_from 'server_ip=192.0.2.10' "offload_client_pubkey=$pub"
{ cat "$offload_tpl"; grep -v '^#' "$offload_tpl"; } >"$sandbox/tpl/authorized_keys.offload.tpl"
run "$sandbox/tpl/authorized_keys.offload.tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "a template carrying a second key line" "holds 2 keys; exactly one is expected"
grep '^#' "$offload_tpl" >"$sandbox/tpl/authorized_keys.offload.tpl"
run "$sandbox/tpl/authorized_keys.offload.tpl" dotfiles-lan-ssh "$sandbox/ak"
expect_failed "a template carrying no key line" "holds 0 keys; exactly one is expected"

echo "15. preconditions"
new_sandbox
full_review_item
run "$sandbox/tpl/unknown.json.tpl" item "$out"
expect_failed "unreadable template" "template not readable"
printf '{}\n' >"$sandbox/tpl/mystery.json.tpl"
run "$sandbox/tpl/mystery.json.tpl" item "$out"
expect_failed "template with no validation rule" "no validation rule for mystery.json.tpl"
run "$review_tpl" 'bad;item' "$out"
expect_failed "item name outside the charset" "item name"
run "$review_tpl"
expect_failed "wrong argument count" "usage"
export OP_STUB_FAIL=1 DOTFILES_OP_VAULT=VaultValue7
run "$review_tpl" itemvalue7 "$out"
expect_failed "op failure" "op item get failed reading the item argument from the vault DOTFILES_OP_VAULT names (Dotfiles Service Account when unset)"
grep -qE 'itemvalue7|VaultValue7' <<<"$log" && ko "op failure: a setting's value reached the message" || ok "op failure: the values stay off stderr"
[ -e "$out" ] && ko "op failure wrote output" || ok "op failure wrote nothing"
unset OP_STUB_FAIL DOTFILES_OP_VAULT
item_from 'cubic_login_pattern=a' 'cubic_login_pattern=b'
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "duplicate field label" "more than one field labelled cubic_login_pattern"

echo "16. op missing"
new_sandbox
rm "$sandbox/bin/op"
for tool in bash dirname jq mktemp; do ln -s "$(command -v "$tool")" "$sandbox/bin/$tool"; done
set +e
log="$(PATH="$sandbox/bin" "$subject" "$review_tpl" dotfiles-bot-review "$out" 2>&1)"
rc=$?
set -e
expect_failed "op not installed" "1Password CLI (op) not installed"

echo "17. the token reaches op through its environment, never argv"
new_sandbox
full_review_item
export OP_SERVICE_ACCOUNT_TOKEN="ops_teststubtoken123"
run "$review_tpl" dotfiles-bot-review "$out"
unset OP_SERVICE_ACCOUNT_TOKEN
grep -q ops_teststubtoken123 "$OP_STUB_ENV" && ok "token in op's environment" || ko "token in op's environment"
grep -q ops_teststubtoken123 "$OP_STUB_ARGV" && ko "token in argv" || ok "token not in argv"
[ "$rc" -eq 0 ] && ok "renders with a token" || ko "renders with a token ($log)"

echo "18. empty fields drop their keys, and an entry left wholly empty drops out"
new_sandbox
# A while-read loop, not mapfile: the macOS CI leg runs bash 3.2.
empty_copilot=()
while IFS= read -r field; do empty_copilot+=("$field"); done \
  < <(full_review_fields | grep '^copilot_' | sed 's/=.*/=/')
full_review_item "${empty_copilot[@]}"
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && ok "renders with the copilot entry unset" || ko "renders with the copilot entry unset ($log)"
if jq -e '.reviewers | has("copilot")' "$out" >/dev/null 2>&1; then ko "empty entry dropped"; else ok "empty entry dropped"; fi
rm -f "$out"
full_review_item "cubic_gating_checks="
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && ok "an empty json reference renders" || ko "an empty json reference renders ($log)"
if jq -e '.reviewers.cubic | has("gating_checks")' "$out" >/dev/null 2>&1; then ko "empty json reference dropped"; else ok "empty json reference dropped"; fi
rm -f "$out"
full_review_item 'cubic_gating_checks=[""]'
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "an empty check name" "gating_checks: must be an array of non-empty strings"
sib="$HOME/.config/dotfiles/sibling-repos.json"
item_from 'repos={"acme/web":{"acme/api":""}}'
run "$sibling_tpl" dotfiles-sibling-repos "$sib"
expect_failed "an empty string inside a json value is kept for the rule" "repos.acme/web.acme/api: clone path must be absolute"

echo "19. text templates: empty values drop their line, values are not template"
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
item_from 'flight_pr_hosts=' mission_control=
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && ok "renders with the value unset" || ko "renders with the value unset ($log)"
if grep -q '^flight_pr_hosts' "$ov" 2>/dev/null; then ko "the empty key's line is dropped"; else ok "the empty key's line is dropped"; fi
item_from 'flight_pr_hosts=[a {{ b }}]' mission_control=
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qxF 'flight_pr_hosts: [a {{ b }}]' "$ov" 2>/dev/null && ok "a value holding {{ lands as data" || ko "a value holding {{ lands as data ($log)"
item_from 'flight_pr_hosts=x' mission_control=
jq '.fields[0].value = "a\rb"' "$OP_STUB_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_ITEM"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "carriage return in a text value" "flight_pr_hosts holds a line break"
printf '{"id":"stub"}\n' >"$OP_STUB_ITEM"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "op output with no fields" "holds no fields"

echo "20. the output's type is checked again just before the rename"
new_sandbox
full_review_item
export OP_STUB_MKDIR="$out"
run "$review_tpl" dotfiles-bot-review "$out"
unset OP_STUB_MKDIR
expect_failed "a directory appearing at the output mid-run" "not a regular file"
if find "$HOME/.config/dotfiles" -name '.bot-review.json.*' | grep -q .; then
  ko "a temp file was left beside the output"
else
  ok "no temp file left beside the output"
fi

echo "21. guards a deletion used to leave green"
new_sandbox
full_review_item
for bad in -flag a/b a@b .item "item "; do
  run "$review_tpl" "$bad" "$out"
  expect_failed "item name $bad" "is not a plain name"
done
run "$review_tpl" "" "$out"
expect_failed "an empty item name" "item name"
export DOTFILES_OP_VAULT="Other Vault"
run "$review_tpl" dotfiles-bot-review "$out"
unset DOTFILES_OP_VAULT
grep -q -- '--vault Other Vault' "$OP_STUB_ARGV" && ok "vault override reaches op" || ko "vault override reaches op"
rm -f "$out"
jq '.reviewers.cubic["{{ op://__OP_VAULT__/__OP_ITEM__/k }}"] = "x"' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "a reference in a key" "unsubstituted template expression in a key"
sib="$HOME/.config/dotfiles/sibling-repos.json"
item_from 'repos={"acme/web":{"acme/api":7}}'
run "$sibling_tpl" dotfiles-sibling-repos "$sib"
expect_failed "a non-string clone path" "repos.acme/web.acme/api: clone path must be absolute"
item_from 'repos={"acme/web":["~/src/api"]}'
run "$sibling_tpl" dotfiles-sibling-repos "$sib"
expect_failed "producers not a map" "repos.acme/web: must map producer repositories to clone paths"
item_from 'repos={}'
printf '{"version": 1, "extra": 1, "repos": "{{ op://__OP_VAULT__/__OP_ITEM__/repos | json }}"}\n' >"$sandbox/tpl/sibling-repos.json.tpl"
run "$sandbox/tpl/sibling-repos.json.tpl" item "$sib"
expect_failed "sibling map unknown field" "unknown top-level field extra"
printf '{"repos": "{{ op://__OP_VAULT__/__OP_ITEM__/repos | json }}"}\n' >"$sandbox/tpl/sibling-repos.json.tpl"
run "$sandbox/tpl/sibling-repos.json.tpl" item "$sib"
expect_failed "sibling map with no version" "sibling-repos.json: no version key"

echo "22. the review schema's structural rules"
schema_dir="$repo/roles/claude/files/skills/bot-review"
new_sandbox
full_review_item
run "$review_tpl" dotfiles-bot-review "$out"
valid="$(jq -c '.' "$out")"
# schema_errors <jq edit on a valid rendered config>: the messages it draws
schema_errors() {
  jq -r -L "$schema_dir" "include \"config-schema\"; $1 | review_config_errors" <<<"$valid" 2>&1 || true
}
# schema_says <label> <jq edit on a valid rendered config> <expected message>
schema_says() {
  local got
  got="$(schema_errors "$2")"
  if grep -qF -- "$3" <<<"$got"; then ok "$1"; else ko "$1: expected \"$3\", got: $got"; fi
}
# schema_clean <label> <jq edit on a valid rendered config>: no message at all
schema_clean() {
  local got
  got="$(schema_errors "$2")"
  if [ -z "$got" ]; then ok "$1"; else ko "$1: $got"; fi
}
[ -z "$(jq -r -L "$schema_dir" 'include "config-schema"; review_config_errors' <<<"$valid")" ] \
  && ok "the rendered fixture config is valid" || ko "the rendered fixture config is valid"
schema_says "unknown hosted field" '.reviewers.cubic.colour = "x"' "reviewers.cubic: unknown field colour"
schema_says "non-string value" '.reviewers.cubic.opt_out_label = 3' "reviewers.cubic.opt_out_label: not a string"
schema_says "login pattern that does not compile" '.reviewers.cubic.login_pattern = "a(["' "reviewers.cubic.login_pattern: does not compile"
schema_says "unknown rerequest field" '.reviewers.cubic.rerequest.when = "x"' "reviewers.cubic.rerequest: unknown field when"
schema_says "a non-string rerequest value" '.reviewers.copilot.rerequest.login = 5' "reviewers.copilot.rerequest.login: not a string"
schema_says "default not under reviewers" '.default = "nobody"' "config: default names nobody"
schema_says "empty reviewers" '.reviewers = {}' "config: reviewers must be a non-empty object"
schema_says "unknown top-level field" '.extra = 1' "config: unknown top-level field extra"
schema_says "cli not an object" '.reviewers.cubic.cli = "x"' "reviewers.cubic.cli: not an object"
schema_says "an entry with nothing" '.reviewers.copilot = {}' "reviewers.copilot: carries neither hosted mechanics nor a cli block"
got="$(jq -r -L "$schema_dir" 'include "config-schema"; .reviewers.copilot = {cli: {}} | review_config_errors' <<<"$valid")"
[ -z "$got" ] && ok "a cli-only entry is valid" || ko "a cli-only entry is valid: $got"
schema_says "gating checks holding a number" '.reviewers.cubic.gating_checks = [1]' "gating_checks: must be an array of non-empty strings"
schema_says "body marker that does not compile" '.reviewers.pr_agent.body_marker_regex = "a(["' "reviewers.pr_agent.body_marker_regex: does not compile"
schema_says "a non-string body marker" '.reviewers.pr_agent.body_marker_regex = 1' "reviewers.pr_agent.body_marker_regex: not a string"
[ "$(jq -r '.reviewers.pr_agent.body_marker_regex' <<<"$valid")" = '(?:\A|\n)<!-- pr-agent-run: ' ] \
  && ok "the body marker renders as a string" || ko "the body marker renders as a string"
label_override='{"acme/widgets": {"rerequest": {"method": "label"}, "opt_in_label": "bot-review"}}'
schema_clean "a per-repository override is valid" ".reviewers.pr_agent.repos = $label_override"
schema_clean "two repositories, each with its own override" '.reviewers.pr_agent.repos = {"acme/widgets": {"request_notes": "x"}, "acme/gadgets": {"request_notes": "y"}}'
schema_clean "an override may turn a boolean off" '.reviewers.pr_agent.repos = {"acme/widgets": {"auto_opt_in": false}}'
schema_clean "an override may set the draft setting and level hint" '.reviewers.pr_agent.draft_policy = "skips-drafts" | .reviewers.pr_agent.draft_setting = "x" | .reviewers.pr_agent.repos = {"acme/widgets": {"draft_setting": "y", "requirement_level_hint": "z"}}'
for field in login_pattern body_marker_regex reviewed_head_regex build_id_regex opt_out_label gating_checks addressed_marker_format finding_key_regex \
  reviewed_head_check repo_config_path reply_suffix feedback_reaction errored_review_regex quota_refusal_regex cli repos; do
  schema_says "an override of how the bot reads ($field)" ".reviewers.pr_agent.repos = {\"acme/widgets\": {\"$field\": \"x\"}}" "reviewers.pr_agent.repos.acme/widgets: cannot replace $field"
done
schema_says "overrides not an object" '.reviewers.pr_agent.repos = "acme/widgets"' "reviewers.pr_agent.repos: not an object"
schema_says "overrides that are null" '.reviewers.pr_agent.repos = null' "reviewers.pr_agent.repos: not an object"
schema_says "an override key that is no repository" '.reviewers.pr_agent.repos = {"widgets": {"request_notes": "x"}}' 'reviewers.pr_agent.repos: "widgets" is no <owner>/<repo> key'
for key in 'acme/widgets\n' '../..' 'acme/..' 'acme/.' 'acme/' '/widgets' 'a.b/widgets' 'acme/wid gets' 'acme/widgets/extra'; do
  schema_says "an override key that is no repository ($key)" ".reviewers.pr_agent.repos = {\"$key\": {\"request_notes\": \"x\"}}" "reviewers.pr_agent.repos: \"$key\" is no <owner>/<repo> key"
done
for key in 'my-org/my.repo_1' 'mona-cat_octo/widgets'; do
  schema_clean "an override key GitHub can hold ($key)" ".reviewers.pr_agent.repos = {\"$key\": {\"request_notes\": \"x\"}}"
done
schema_says "one repository named twice" '.reviewers.pr_agent.repos = {"acme/widgets": {"request_notes": "x"}, "Acme/Widgets": {"request_notes": "y"}}' 'reviewers.pr_agent.repos: "Acme/Widgets" and "acme/widgets" name one repository'
schema_says "one repository named twice, a key holding a newline kept on one line" '.reviewers.pr_agent.repos = {"acme/widgets\n": {"request_notes": "x"}, "Acme/Widgets\n": {"request_notes": "y"}}' 'reviewers.pr_agent.repos: "Acme/Widgets\n" and "acme/widgets\n" name one repository'
schema_says "an override that is no object" '.reviewers.pr_agent.repos = {"acme/widgets": "label"}' "reviewers.pr_agent.repos.acme/widgets: must be an object naming the fields it replaces"
schema_says "an empty override" '.reviewers.pr_agent.repos = {"acme/widgets": {}}' "reviewers.pr_agent.repos.acme/widgets: must be an object naming the fields it replaces"
schema_says "an override of an unknown field" '.reviewers.pr_agent.repos = {"acme/widgets": {"colour": "x"}}' "reviewers.pr_agent.repos.acme/widgets: cannot replace colour"
schema_says "an override that clears a field" '.reviewers.pr_agent.repos = {"acme/widgets": {"request_notes": ""}}' "reviewers.pr_agent.repos.acme/widgets.request_notes: empty"
schema_says "an override with an unknown method" '.reviewers.pr_agent.repos = {"acme/widgets": {"rerequest": {"method": "pigeon"}}}' "reviewers.pr_agent.repos.acme/widgets.rerequest.method: must be one of"
while IFS='|' read -r override expected; do
  schema_says "an override breaking a field rule ($override)" ".reviewers.pr_agent.repos = {\"acme/widgets\": $override}" "reviewers.pr_agent.repos.acme/widgets$expected"
done <<'CASES'
{"rerequest": "label"}|.rerequest: not an object
{"rerequest": {"method": "comment"}}|.rerequest: method comment needs command
{"draft_policy": "never"}|.draft_policy: must be one of
{"draft_policy": "skips-drafts"}|: draft_policy skips-drafts needs draft_setting
{"auto_opt_in": true}|: auto_opt_in needs opt_in_label
{"opt_in_label": 3}|.opt_in_label: not a string
CASES
got="$(jq -r -L "$schema_dir" 'include "config-schema"; .reviewers.pr_agent.repos = "{{ op://__OP_VAULT__/__OP_ITEM__/pr_agent_repos }}" | review_template_errors' "$review_tpl")"
grep -qxF "reviewers.pr_agent.repos: takes a | json reference" <<<"$got" \
  && ok "the template's repos reference must be typed" || ko "the template's repos reference must be typed: $got"
got="$(schema_errors '.reviewers.pr_agent.body_marker_regex = "(" | .reviewers.pr_agent.repos = {"acme/widgets": {"request_notes": "x"}}')"
[ "$got" = "reviewers.pr_agent.body_marker_regex: does not compile as a regex" ] \
  && ok "an entry's own error is reported once, never against an override leaving its field alone" \
  || ko "an entry's own error is reported once, never against an override leaving its field alone: $got"
got="$(schema_errors '.reviewers.pr_agent.opt_in_label = 3 | .reviewers.pr_agent.repos = {"acme/widgets": {"opt_in_label": 4}}')"
[ "$got" = 'reviewers.pr_agent.opt_in_label: not a string
reviewers.pr_agent.repos.acme/widgets.opt_in_label: not a string' ] \
  && ok "an override swapping the entry's invalid value is reported against the override too" \
  || ko "an override swapping the entry's invalid value is reported against the override too: $got"
got="$(schema_errors '.reviewers.pr_agent.auto_opt_in = true | .reviewers.pr_agent.repos = {"acme/widgets": {"opt_in_label": false}}')"
[ "$got" = 'reviewers.pr_agent: auto_opt_in needs opt_in_label
reviewers.pr_agent.repos.acme/widgets.opt_in_label: not a string' ] \
  && ok "an entry's cross-field error stays the entry's when an override changes a field it names" \
  || ko "an entry's cross-field error stays the entry's when an override changes a field it names: $got"
got="$(schema_errors '.reviewers.pr_agent.repos = {"acme/widgets": {"colour": "x", "request_notes": "", "draft_policy": "never"}, "acme/gadgets": {"opt_out_label": "y"}}')"
[ "$got" = 'reviewers.pr_agent.repos.acme/widgets: cannot replace colour
reviewers.pr_agent.repos.acme/widgets.request_notes: empty; an override replaces a field, it cannot clear one
reviewers.pr_agent.repos.acme/widgets.draft_policy: must be one of reviews-drafts, skips-drafts, got "never"
reviewers.pr_agent.repos.acme/gadgets: cannot replace opt_out_label' ] \
  && ok "every violation in every override is reported" || ko "every violation in every override is reported: $got"
while IFS='|' read -r override expected; do
  got="$(schema_errors ".reviewers.pr_agent.repos = {\"acme/widgets\": $override}")"
  [ "$got" = "reviewers.pr_agent.repos.acme/widgets$expected" ] \
    && ok "a refused override field is named once ($override)" \
    || ko "a refused override field is named once ($override): $got"
done <<'CASES'
{"gating_checks": "x"}|: cannot replace gating_checks
{"login_pattern": ""}|: cannot replace login_pattern
{"rerequest": {"method": "comment", "command": ""}}|.rerequest.command: empty; an override replaces a field, it cannot clear one
{"rerequest": {"method": "comment", "command": null}}|.rerequest.command: empty; an override replaces a field, it cannot clear one
CASES
got="$(schema_errors '.reviewers.pr_agent.repos = {"acme/widgets": {"rerequest": null}}')"
[ "$got" = "reviewers.pr_agent.repos.acme/widgets.rerequest: empty; an override replaces a field, it cannot clear one" ] \
  && ok "a cleared override field is named once" || ko "a cleared override field is named once: $got"
got="$(schema_errors '.reviewers.pr_agent.draft_policy = "never" | .reviewers.pr_agent.repos = {"acme/widgets": {"draft_policy": ""}}')"
[ "$got" = 'reviewers.pr_agent.draft_policy: must be one of reviews-drafts, skips-drafts, got "never"
reviewers.pr_agent.repos.acme/widgets.draft_policy: empty; an override replaces a field, it cannot clear one' ] \
  && ok "clearing a field with an error of its own names the clearing, not the entry's error again" \
  || ko "clearing a field with an error of its own names the clearing, not the entry's error again: $got"
got="$(schema_errors '.reviewers.pr_agent.repos = {"acme/widgets": {"rerequest": {"method": "comment", "command": "/review", "incremental_command": ""}}}')"
[ "$got" = "reviewers.pr_agent.repos.acme/widgets.rerequest.incremental_command: empty; an override replaces a field, it cannot clear one" ] \
  && ok "an override's empty rerequest field is refused" || ko "an override's empty rerequest field is refused: $got"
got="$(schema_errors '.reviewers.pr_agent.repos = {"acme/widgets": {"rerequest": {"method": "comment", "command": "/review", "colour": ""}}}')"
[ "$got" = "reviewers.pr_agent.repos.acme/widgets.rerequest: unknown field colour" ] \
  && ok "an override's empty unknown rerequest field is named unknown, not cleared" \
  || ko "an override's empty unknown rerequest field is named unknown, not cleared: $got"
schema_clean "an override is checked with the entry's own fields" '.reviewers.pr_agent.opt_in_label = "bot-review" | .reviewers.pr_agent.repos = {"acme/widgets": {"rerequest": {"method": "label"}}}'
# for_repo <owner/repo> <jq filter over the entry that repository reads>, with
# $label_override as the entry's repos map
for_repo() {
  jq -c -L "$schema_dir" --argjson o "$label_override" --arg repo "$1" \
    "include \"config-schema\"; .reviewers.pr_agent.repos = \$o | reviewer_for_repo(\"pr_agent\"; \$repo) | $2" <<<"$valid" 2>&1 || true
}
[ "$(for_repo Acme/Widgets '[.rerequest, .opt_in_label, has("repos")]')" = '[{"method":"label"},"bot-review",false]' ] \
  && ok "the override replaces its fields whole, the repository matched ignoring case" \
  || ko "the override replaces its fields whole, the repository matched ignoring case: $(for_repo Acme/Widgets .)"
[ "$(jq -c -L "$schema_dir" --argjson o "$label_override" 'include "config-schema"; .reviewers.pr_agent.repos = ($o | with_entries(.key |= ascii_upcase)) | reviewer_for_repo("pr_agent"; "acme/widgets") | .rerequest' <<<"$valid")" = '{"method":"label"}' ] \
  && ok "an override key is matched ignoring its own case" || ko "an override key is matched ignoring its own case"
[ "$(jq -c -L "$schema_dir" 'include "config-schema"; .reviewers.pr_agent.opt_in_label = "x" | .reviewers.pr_agent.auto_opt_in = true | .reviewers.pr_agent.repos = {"acme/widgets": {"auto_opt_in": false}} | reviewer_for_repo("pr_agent"; "acme/widgets") | .auto_opt_in' <<<"$valid")" = false ] \
  && ok "an override turning a boolean off reads as off" || ko "an override turning a boolean off reads as off"
[ "$(for_repo acme/other '[.rerequest.method, .rerequest.command, has("opt_in_label"), has("repos")]')" = '["comment","/review",false,false]' ] \
  && ok "a repository with no override reads the entry as written" \
  || ko "a repository with no override reads the entry as written: $(for_repo acme/other .)"
[ "$(for_repo Acme/Widgets 'del(.rerequest, .opt_in_label)')" = "$(jq -c '.reviewers.pr_agent | del(.rerequest, .opt_in_label)' <<<"$valid")" ] \
  && ok "the override leaves the entry's other fields in place" || ko "the override leaves the entry's other fields in place"
# The skill's own call, as skill-contracts.sh pins it in SKILL.md.
[ "$(jq -c -L "$schema_dir" --arg name pr_agent --arg repo acme/widgets 'include "config-schema"; reviewer_for_repo($name; $repo)' <<<"$valid")" = "$(jq -c '.reviewers.pr_agent' <<<"$valid")" ] \
  && ok "an entry with no overrides reads as written" || ko "an entry with no overrides reads as written"
# read_refused <label> <jq edit on a valid rendered config> <reviewer> <repository> <expected message> [text the message must not hold]
read_refused() {
  local got rc=0
  got="$(jq -c -L "$schema_dir" --arg n "$3" --arg r "$4" "include \"config-schema\"; $2 | reviewer_for_repo(\$n; \$r)" <<<"$valid" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ] && grep -qF -- "$5" <<<"$got" && { [ -z "${6:-}" ] || ! grep -qF -- "$6" <<<"$got"; }; then ok "$1"; else ko "$1 (exit $rc): $got"; fi
}
read_refused "an unknown reviewer name is refused" . nobody acme/widgets "no reviewer named nobody"
read_refused "a config with no reviewers map is refused" '.reviewers = []' pr_agent acme/widgets "no reviewer named pr_agent"
for repos_value in '"x"' null false '[]'; do
  read_refused "an overrides map the renderer never checked is refused, not read as none ($repos_value)" ".reviewers.pr_agent.repos = $repos_value" pr_agent acme/widgets "pr_agent.repos: not an object"
done
for override_value in null '"label"' '[]' '{}'; do
  read_refused "an override the renderer never checked is refused, not read as none ($override_value)" ".reviewers.pr_agent.repos = {\"acme/widgets\": $override_value}" pr_agent Acme/Widgets "pr_agent.repos.acme/widgets: must be an object naming the fields it replaces"
done
read_refused "an override of who the bot is is refused at read time, not merged" '.reviewers.pr_agent.repos = {"acme/widgets": {"login_pattern": ".*"}}' pr_agent acme/widgets "pr_agent.repos.acme/widgets: cannot replace login_pattern"
read_refused "a malformed override is refused even for another repository" '.reviewers.pr_agent.repos = {"acme/gadgets": {"rerequest": {"method": "label"}}}' pr_agent acme/widgets "pr_agent.repos.acme/gadgets.rerequest: method label needs opt_in_label"
read_refused "two keys naming one repository are refused, never the first one read" '.reviewers.pr_agent.repos = {"Acme/Widgets": {"request_notes": "x"}, "acme/widgets": {"request_notes": "y"}}' pr_agent acme/widgets 'pr_agent.repos: "Acme/Widgets" and "acme/widgets" name one repository'
read_refused "a key naming no repository is refused at read time" '.reviewers.pr_agent.repos = {"widgets": {"request_notes": "x"}}' pr_agent acme/widgets 'pr_agent.repos: "widgets" is no <owner>/<repo> key'
read_refused "an override clearing a field is refused at read time, not read as cleared" '.reviewers.pr_agent.repos = {"acme/widgets": {"request_notes": ""}}' pr_agent acme/widgets "pr_agent.repos.acme/widgets.request_notes: empty; an override replaces a field, it cannot clear one"
for entry_value in null '"x"'; do
  read_refused "a reviewer entry that is no object is refused, naming it ($entry_value)" ".reviewers.pr_agent = $entry_value" pr_agent acme/widgets "pr_agent: not an object"
done
got="$(jq -c -L "$schema_dir" 'include "config-schema"; .reviewers.pr_agent.body_marker_regex = "(" | .reviewers.pr_agent.repos = {"acme/widgets": {"request_notes": "x"}} | reviewer_for_repo("pr_agent"; "acme/widgets") | [.body_marker_regex, .request_notes]' <<<"$valid" 2>&1)" \
  && [ "$got" = '["(","x"]' ] \
  && ok "an entry's own error alone is not refused at read time" \
  || ko "an entry's own error alone is not refused at read time: $got"
got="$(jq -c -L "$schema_dir" 'include "config-schema"; .reviewers.pr_agent.draft_policy = "never" | .reviewers.pr_agent.repos = {"acme/widgets": {"draft_policy": "never"}} | reviewer_for_repo("pr_agent"; "acme/widgets") | .draft_policy' <<<"$valid" 2>&1)" \
  && [ "$got" = '"never"' ] \
  && ok "an override keeping the entry's own invalid value introduces nothing and is read" \
  || ko "an override keeping the entry's own invalid value introduces nothing and is read: $got"
while IFS='|' read -r entry override expected; do
  read_refused "an override swapping an invalid value whose message omits it is refused ($override)" ".reviewers.pr_agent += $entry | .reviewers.pr_agent.repos = {\"acme/widgets\": $override}" pr_agent acme/widgets "pr_agent.repos.acme/widgets$expected"
done <<'CASES'
{"opt_in_label": "x", "auto_opt_in": "yes"}|{"auto_opt_in": "no"}|.auto_opt_in: must be true or false
{"opt_in_label": 3}|{"opt_in_label": 4}|.opt_in_label: not a string
{"rerequest": "x"}|{"rerequest": "y"}|.rerequest: not an object
{"rerequest": {"method": "comment", "command": "/review", "login": 3}}|{"rerequest": {"method": "comment", "command": "/review", "login": 4}}|.rerequest.login: not a string
CASES
while IFS='|' read -r entry override; do
  got="$(jq -c -L "$schema_dir" "include \"config-schema\"; .reviewers.pr_agent += $entry | .reviewers.pr_agent.repos = {\"acme/widgets\": $override} | reviewer_for_repo(\"pr_agent\"; \"acme/widgets\") | has(\"repos\")" <<<"$valid" 2>&1)" \
    && [ "$got" = false ] \
    && ok "an override leaving the entry's own error as it was is read ($override)" \
    || ko "an override leaving the entry's own error as it was is read ($override): $got"
done <<'CASES'
{"opt_in_label": 3}|{"opt_in_label": 3}
{"rerequest": "x"}|{"rerequest": "x"}
{"rerequest": {"method": "comment", "command": "/review", "login": 3}}|{"rerequest": {"login": 3, "command": "/review", "method": "comment"}}
{"auto_opt_in": true}|{"auto_opt_in": true}
{"auto_opt_in": true}|{"request_notes": "n"}
CASES
read_refused "an override changing a field brings back the entry's own error about it" '.reviewers.pr_agent.rerequest = {"method": "label"} | .reviewers.pr_agent.repos = {"acme/widgets": {"rerequest": {"method": "label", "login": "z"}}}' pr_agent acme/widgets "pr_agent.repos.acme/widgets.rerequest: method label needs opt_in_label"
read_refused "an override adding an error to an entry with an error of its own is refused, naming only the override's" '.reviewers.pr_agent.body_marker_regex = "(" | .reviewers.pr_agent.repos = {"acme/widgets": {"draft_policy": "never"}}' pr_agent acme/widgets "pr_agent.repos.acme/widgets.draft_policy: must be one of" body_marker_regex
read_refused "an override swapping the entry's invalid value for another invalid one is refused" '.reviewers.pr_agent.draft_policy = "never" | .reviewers.pr_agent.repos = {"acme/widgets": {"draft_policy": "sometimes"}}' pr_agent acme/widgets 'pr_agent.repos.acme/widgets.draft_policy: must be one of reviews-drafts, skips-drafts, got "sometimes"'
[ "$(for_repo acme/widget '.rerequest.method')" = '"comment"' ] && [ "$(for_repo acme/widgets-two '.rerequest.method')" = '"comment"' ] \
  && ok "an override applies to its own repository only, never one sharing a prefix" \
  || ko "an override applies to its own repository only, never one sharing a prefix"
for repo_arg in '' '<o>/<r>' 'https://github.com/acme/widgets' 'acme/' '/widgets' 'acme/widgets
'; do
  read_refused "a repository argument of the wrong shape is refused ($repo_arg)" . pr_agent "$repo_arg" "is no <owner>/<repo>"
done

echo "23. arrays of references, documents, text-mode gaps, write failures"
new_sandbox
{ full_review_fields; printf '%s\n' a= b= c=x; } | to_item
jq '.reviewers.cubic.gating_checks = ["{{ op://__OP_VAULT__/__OP_ITEM__/a }}", "{{ op://__OP_VAULT__/__OP_ITEM__/b }}"]' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
if [ "$rc" -eq 0 ] && ! jq -e '.reviewers.cubic | has("gating_checks")' "$out" >/dev/null; then
  ok "an array whose references are all empty drops its key"
else
  ko "an array whose references are all empty drops its key ($log)"
fi
jq '.reviewers.cubic.gating_checks = ["{{ op://__OP_VAULT__/__OP_ITEM__/a }}", "{{ op://__OP_VAULT__/__OP_ITEM__/c }}"]' "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
[ "$(jq -c '.reviewers.cubic.gating_checks' "$out" 2>/dev/null)" = '["x"]' ] && ok "an array keeps its non-empty references" || ko "an array keeps its non-empty references ($log)"
: >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "an empty JSON template" "exactly one JSON document"
cat "$review_tpl" "$review_tpl" >"$sandbox/tpl/bot-review.json.tpl"
run "$sandbox/tpl/bot-review.json.tpl" dotfiles-bot-review "$out"
expect_failed "a JSON template holding two documents" "exactly one JSON document"
item_from 'flight_pr_hosts='
printf 'flight_pr_hosts: {{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_host }}\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/ov.yml"
expect_failed "a text reference to a field the item lacks" "the item has no field flight_pr_host"
printf 'flight_pr_hosts: [{{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_hosts }}]\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/ov.yml"
grep -qxF 'flight_pr_hosts: []' "$sandbox/ov.yml" 2>/dev/null && ok "only a whole-value reference drops its line" || ko "only a whole-value reference drops its line ($log)"
full_review_item
rm -f "$out"
# Each shim fails only the renderer's own write step; the fake op uses cat too.
for case in "mv:could not move the rendered file" "cat:could not write"; do
  tool="${case%%:*}"
  printf '#!/bin/sh\ncase "$*" in *rendered*|*.bot-review.json.*) exit 1 ;; esac\nexec %s "$@"\n' \
    "$(command -v "$tool")" >"$sandbox/bin/$tool"
  chmod +x "$sandbox/bin/$tool"
  run "$review_tpl" dotfiles-bot-review "$out"
  rm "$sandbox/bin/$tool"
  expect_failed "a failing $tool" "${case#*:}"
  if [ -e "$out" ] || find "$HOME/.config/dotfiles" -name '.bot-review.json.*' | grep -q .; then
    ko "a failing $tool left a file behind"
  else
    ok "a failing $tool left nothing behind"
  fi
done
(umask 0477 && "$subject" "$review_tpl" dotfiles-bot-review "$out" >/dev/null 2>&1) || true
[ -f "$out" ] && [ "$(mode_of "$out")" = 600 ] && ok "mode 0600 under a restrictive umask" || ko "mode 0600 under a restrictive umask ($( [ -e "$out" ] && mode_of "$out"))"

echo "24. the quota-stop keys"
new_sandbox
full_review_item "cubic_quota_refusal_regex=(usage|review) limit" "cubic_request_notes=first pass full, later ones incremental"
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && ok "renders the two keys" || ko "renders the two keys ($log)"
[ "$(jq -r '.reviewers.cubic | [.quota_refusal_regex, .request_notes] | join("|")' "$out" 2>/dev/null)" \
  = '(usage|review) limit|first pass full, later ones incremental' ] \
  && ok "each lands as a string" || ko "each lands as a string"
if jq -e '.reviewers.copilot | has("quota_refusal_regex")' "$out" >/dev/null 2>&1; then ko "left empty, a key drops"; else ok "left empty, a key drops"; fi
full_review_item "cubic_quota_refusal_regex=limit (["
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a quota pattern that does not compile" "reviewers.cubic.quota_refusal_regex: does not compile"

echo "25. output shape and early refusals"
new_sandbox
full_review_item "cubic_opt_out_label="
run "$review_tpl" dotfiles-bot-review "$out"
grep -q '^FAILED: ' <<<"$log" && ok "FAILED starts its own line after a violation list" || ko "FAILED starts its own line ($log)"
grep -qx '  - reviewers.cubic: missing required field opt_out_label' <<<"$log" && ok "each violation on its own line" || ko "each violation on its own line ($log)"
ln -s "$sandbox/elsewhere" "$out"
: >"$OP_STUB_ARGV"
run "$review_tpl" dotfiles-bot-review "$out"
[ -s "$OP_STUB_ARGV" ] && ko "a symlinked output still reached op" || ok "a symlinked output is refused before op runs"
rm -f "$out"
item_from 'flight_pr_hosts=[a]'
printf -- '---\nflight_pr_hosts: {{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_hosts }}\n' >"$sandbox/tpl/planwright.yml.tpl"
run "$sandbox/tpl/planwright.yml.tpl" item "$sandbox/ov.yml"
[ "$rc" -eq 0 ] && ok "a --- document marker is allowed in the overlay" || ko "a --- document marker is allowed ($log)"
schema_dir="$repo/roles/claude/files/skills/bot-review"
got="$(jq -n -r -L "$schema_dir" 'include "config-schema"; {reviewers: {a: {cli: {}}}} | review_config_errors')"
grep -qF 'config: missing required field default' <<<"$got" && ok "a missing default is named" || ko "a missing default is named ($got)"

echo "26. the finding key and its marker are optional together"
new_sandbox
full_review_item "cubic_finding_key_regex=" "cubic_addressed_marker_format="
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && ok "renders with neither" || ko "renders with neither ($log)"
full_review_item "cubic_finding_key_regex="
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && ok "a marker without a key regex renders" || ko "a marker without a key regex renders ($log)"
full_review_item "cubic_addressed_marker_format="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a key regex without its marker" "reviewers.cubic: finding_key_regex needs addressed_marker_format"

echo "27. the work item: read only when configured, with its own account"
work_fields() {
  printf '%s\n' \
    "work_review_login_pattern=work-bot(-2)?\\[bot\\]" \
    "work_review_rerequest_method=push" "work_review_rerequest_login=" \
    "work_review_rerequest_command=" "work_review_rerequest_incremental_command=" \
    "work_review_reviewed_head_regex=" "work_review_reviewed_head_check=Work Review" \
    "work_review_finding_key_regex=" "work_review_build_id_regex=/builds/([0-9a-f-]+)" \
    "work_review_draft_policy=skips-drafts" "work_review_draft_setting=the opt-in label overrides it" \
    "work_review_opt_out_label=no-review" "work_review_opt_in_label=review-me" \
    "work_review_auto_opt_in=true" "work_review_addressed_marker_format=<!-- ack:{key} -->" \
    "work_review_gating_checks=[\"Work Review\"]" "work_review_requirement_level_hint=" \
    "work_review_repo_config_path=" "work_review_reply_suffix=[ack]" \
    "work_review_feedback_reaction=" "work_review_errored_review_regex=not_reviewed" \
    "work_review_quota_refusal_regex=" "work_review_request_notes="
}
# work_item [<label=value> overrides...]: the stubbed work item.
work_item() {
  export OP_STUB_WORK_ITEM="$sandbox/work-item.json"
  with_overrides work_fields "$@" | to_item "$OP_STUB_WORK_ITEM"
}
new_sandbox
full_review_item
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && ok "unconfigured: renders" || ko "unconfigured: renders ($log)"
[ "$(jq -c '.reviewers | keys' "$out")" = '["copilot","cubic","pr_agent"]' ] && ok "unconfigured: the work entry drops out" || ko "unconfigured: the work entry drops out ($(jq -c '.reviewers | keys' "$out"))"
grep -q -- '--account' "$OP_STUB_ARGV" && ko "unconfigured: op asked for another account" || ok "unconfigured: one op read"
new_sandbox
full_review_item
work_item
export DOTFILES_OP_WORK_ACCOUNT=work.example.com DOTFILES_OP_WORK_VAULT="Work Vault" DOTFILES_OP_WORK_ITEM=work-item
export OP_SERVICE_ACCOUNT_TOKEN="ops_teststubtoken123"
run "$review_tpl" dotfiles-bot-review "$out"
unset OP_SERVICE_ACCOUNT_TOKEN
[ "$rc" -eq 0 ] && ok "configured: renders" || ko "configured: renders ($log)"
[ "$(jq -c '.reviewers | keys' "$out")" = '["copilot","cubic","pr_agent","work-review"]' ] && ok "configured: the work entry lands" || ko "configured: the work entry lands ($log)"
jq -e '.reviewers["work-review"] | .login_pattern == "work-bot(-2)?\\[bot\\]" and .auto_opt_in == true
  and .gating_checks == ["Work Review"] and .reviewed_head_check == "Work Review"
  and (has("finding_key_regex") | not) and (has("reviewed_head_regex") | not)' "$out" >/dev/null \
  && ok "configured: values typed and verbatim, empty ones dropped" || ko "configured: values ($(jq -c '.reviewers["work-review"]' "$out"))"
grep -qx -- 'item get work-item --vault Work Vault --account work.example.com --format json --reveal' "$OP_STUB_ARGV" \
  && ok "configured: the work read names its account" || ko "configured: the work read ($(cat "$OP_STUB_ARGV"))"
if awk -F '\t' '$2 ~ / --account / { n++; if ($1 != "") bad = 1 } END { exit !(n == 1 && !bad) }' "$OP_STUB_ARGV.calls"; then
  ok "configured: no token on the work read"
else
  ko "configured: the token reached the work read ($(cat "$OP_STUB_ARGV.calls"))"
fi
[ "$(jq -c '.reviewers.cubic.gating_checks' "$out")" = '["cubic/review"]' ] && ok "configured: the default item's entries unchanged" || ko "configured: the default item's entries unchanged"
work_item "work_review_auto_opt_in=yes"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a non-JSON boolean" "work item field work_review_auto_opt_in does not hold valid JSON"
work_item "work_review_auto_opt_in=\"true\""
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a string boolean" "reviewers.work-review.auto_opt_in: must be true or false"
work_item "work_review_opt_in_label="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "auto opt-in with no label" "reviewers.work-review: auto_opt_in needs opt_in_label"
work_item "work_review_opt_in_label=" "work_review_auto_opt_in=false"
run "$review_tpl" dotfiles-bot-review "$out"
[ "$rc" -eq 0 ] && [ "$(jq '.reviewers["work-review"].auto_opt_in' "$out")" = false ] \
  && ok "auto opt-in off needs no label, and lands typed" || ko "auto opt-in off needs no label ($log)"
work_item "work_review_auto_opt_in=1"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a number for the boolean" "reviewers.work-review.auto_opt_in: must be true or false"
work_item "work_review_reviewed_head_regex=reviewed ([0-9a-f]{40})"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "both reviewed-head sources" "set reviewed_head_regex or reviewed_head_check, not both"
for padded in "Work Review " " Work Review"; do
  work_item "work_review_reviewed_head_check=$padded"
  run "$review_tpl" dotfiles-bot-review "$out"
  expect_failed "a padded check name ('$padded')" "reviewed_head_check: leading or trailing whitespace"
done
work_item
jq '.fields += [.fields[0]]' "$OP_STUB_WORK_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_WORK_ITEM"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a work item with a duplicated label" "more than one field labelled"
work_item "work_review_reviewed_head_check=" "work_review_reviewed_head_regex="
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "the work entry still needs its required fields" "reviewers.work-review: missing required field reviewed_head_regex"
work_item
jq 'del(.fields[] | select(.label == "work_review_reply_suffix"))' "$OP_STUB_WORK_ITEM" >"$sandbox/i" && mv "$sandbox/i" "$OP_STUB_WORK_ITEM"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a field the work item lacks" "the work item has no field work_review_reply_suffix"
work_item
export OP_STUB_FAIL_WORK=1
run "$review_tpl" dotfiles-bot-review "$out"
unset OP_STUB_FAIL_WORK
expect_failed "a failing work read" "op item get failed reading the work item DOTFILES_OP_WORK_ACCOUNT, DOTFILES_OP_WORK_VAULT and DOTFILES_OP_WORK_ITEM name"
grep -qE 'work\.example\.com|Work Vault|work-item' <<<"$log" && ko "a failing work read: a setting's value reached the message" || ok "a failing work read: the values stay off stderr"
printf '{"id":"stub"}\n' >"$OP_STUB_WORK_ITEM"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a work item with no fields" "could not read the work item DOTFILES_OP_WORK_ITEM names"
grep -qE 'work-item|Work Vault|work\.example\.com' <<<"$log" && ko "an unreadable work item: a setting's value reached the message" || ok "an unreadable work item: the values stay off stderr"
work_item
for v in DOTFILES_OP_WORK_ACCOUNT DOTFILES_OP_WORK_VAULT DOTFILES_OP_WORK_ITEM; do
  (unset "$v"; run "$review_tpl" dotfiles-bot-review "$out"; expect_failed "a partial work source ($v unset)" "must be set together or not at all"; echo "$pass $fail" >"$sandbox/counts")
  read -r pass fail <"$sandbox/counts"
done
for bad in "DOTFILES_OP_WORK_ACCOUNT=a b.example.com" "DOTFILES_OP_WORK_ACCOUNT=a/b" \
  "DOTFILES_OP_WORK_VAULT=-v" "DOTFILES_OP_WORK_VAULT=v@w" \
  "DOTFILES_OP_WORK_ITEM=a/b" "DOTFILES_OP_WORK_ITEM=-i" "DOTFILES_OP_WORK_ITEM=i@x" \
  "DOTFILES_OP_WORK_VAULT=$(printf 'v\033[31mred')" "DOTFILES_OP_WORK_ACCOUNT=secretvalue=abc" \
  "DOTFILES_OP_WORK_VAULT=Work Vault " "DOTFILES_OP_WORK_VAULT= v" "DOTFILES_OP_WORK_ITEM=.hidden" "DOTFILES_OP_WORK_ITEM=_x"; do
  (export "${bad?}"; run "$review_tpl" dotfiles-bot-review "$out"; expect_failed "bad ${bad%%=*}" "${bad%%=*} is not a plain name"
   if grep -qF -- "${bad#*=}" <<<"$log"; then ko "bad ${bad%%=*}: the value reached the message"; else ok "bad ${bad%%=*}: the value stays out of the message"; fi
   echo "$pass $fail" >"$sandbox/counts")
  read -r pass fail <"$sandbox/counts"
done
unset DOTFILES_OP_WORK_ITEM
export DOTFILES_OP_WORK_ITEM=work-item DOTFILES_OP_WORK_ACCOUNT=--evil
: >"$OP_STUB_ARGV"
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "an account that reads as a flag" "DOTFILES_OP_WORK_ACCOUNT is not a plain name"
[ -s "$OP_STUB_ARGV" ] && ko "a bad work setting still reached op" || ok "a bad work setting is refused before any op call"
export DOTFILES_OP_WORK_ACCOUNT="wörk.example.com"
LC_ALL=en_US.UTF-8 run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a non-ASCII account under a UTF-8 locale" "is not a plain name"
export DOTFILES_OP_WORK_ACCOUNT=work.example.com DOTFILES_OP_WORK_VAULT=a/b
run "$review_tpl" dotfiles-bot-review "$out"
expect_failed "a vault with a path separator" "is not a plain name"
export DOTFILES_OP_WORK_VAULT="Work Vault"
: >"$OP_STUB_ARGV"
item_from "flight_pr_hosts=[a]" mission_control=
run "$overlay_tpl" dotfiles-planwright-overlay "$sandbox/ov.yml"
grep -q -- '--account' "$OP_STUB_ARGV" && ko "a template with no work reference read the work item" || ok "a template with no work reference reads one item"
export DOTFILES_OP_WORK_ITEM=work-item
: >"$OP_STUB_ARGV"
printf 'flight_pr_hosts: {{ op://__OP_WORK_VAULT__/__OP_WORK_ITEM__/flight_pr_hosts }}\n' >"$sandbox/tpl/planwright.yml.tpl"
item_from "flight_pr_hosts=[a]"
run "$sandbox/tpl/planwright.yml.tpl" dotfiles-planwright-overlay "$sandbox/ov2.yml"
expect_failed "a work reference in a text template" "unsubstituted template expression"
grep -q -- '--account' "$OP_STUB_ARGV" && ko "a text template read the work item" || ok "a text template never reads the work item"
: >"$OP_STUB_ARGV"
item_from 'repos={"acme/web":{"acme/api":"/src/api"}}'
run "$sibling_tpl" dotfiles-sibling-repos "$HOME/.config/dotfiles/sibling-repos.json"
[ "$rc" -eq 0 ] && ! grep -q -- '--account' "$OP_STUB_ARGV" \
  && ok "a JSON template with no work reference reads one item" || ko "a JSON template with no work reference reads one item ($log)"
unset DOTFILES_OP_WORK_ACCOUNT DOTFILES_OP_WORK_VAULT DOTFILES_OP_WORK_ITEM
schema_dir="$repo/roles/claude/files/skills/bot-review"
got="$(jq -r -L "$schema_dir" 'include "config-schema"; .reviewers.cubic.opt_in_label = "{{ op://__OP_WORK_VAULT__/__OP_WORK_ITEM__/x }}" | review_template_errors' "$review_tpl")"
grep -qF 'reviewers.cubic: references both the default item and the work item' <<<"$got" && ok "one entry draws on one item" || ko "one entry draws on one item ($got)"
got="$(jq -n -r -L "$schema_dir" 'include "config-schema"; {reviewed_head_regex: "", reviewed_head_check: "C", rerequest: {method: "push"}} | _rendered_value_errors("p")')"
grep -q 'not both' <<<"$got" && ko "an empty regex beside a check is refused ($got)" || ok "an empty regex beside a check is not 'both'"
got="$(jq -n -r -L "$schema_dir" 'include "config-schema"; {reviewed_head_check: 5} | _rendered_value_errors("p")')"
grep -qx 'p.reviewed_head_check: not a string' <<<"$got" && ok "a non-string check name is named, not a jq error" || ko "a non-string check name ($got)"
got="$(jq -r -L "$schema_dir" 'include "config-schema"; .reviewers["work-review"].cli = {binary: "{{ op://__OP_VAULT__/__OP_ITEM__/x }}"} | review_template_errors' "$review_tpl")"
[ -z "$got" ] && ok "a cli block is outside the one-item rule" || ko "a cli block is outside the one-item rule ($got)"

echo "28. overlay: mission control's own writes survive the render, nothing else does"
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
sup="$HOME/.config/dotfiles/planwright-overlay.supplement.yml"
snap="$HOME/.config/dotfiles/planwright-overlay.rendered"
block_item $'mission_control_programs: [alpha]\nprogram_alpha_duties: [a]\nprogram_alpha_home: /h'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && cmp -s "$ov" "$snap" && ok "the first render records its snapshot" || ko "the first render records its snapshot ($log)"
[ "$(mode_of "$snap")" = 600 ] && ok "snapshot at 0600" || ko "snapshot at 0600"
[ -e "$sup" ] && ko "a supplement appeared with nothing to keep" || ok "no supplement while nothing differs"
# The header test planwright's mc-config.sh applies: its leading comment block
# must not say another tool renders the file, or every write is refused.
header="$(awk '/^[[:space:]]*$/ { next } !/^[[:space:]]*#/ { exit } { sub(/^[[:space:]]*#+[[:space:]]*/, ""); s = s " " $0 } END { print s }' "$ov")"
if grep -Eiq 'do not edit|generated (by|from)|rendered (by|from)|managed by|ansible managed|overwritten' <<<"$header"; then
  ko "the overlay header reads as managed elsewhere to mission control ($header)"
else
  ok "the overlay header lets mission control write"
fi
# What mc-config.sh does: rewrite a key in place, add a knob, drop a key.
sed -i.bak -e 's/^program_alpha_duties: .*/program_alpha_duties: [a, b]/' -e '/^program_alpha_home:/d' \
  -e 's/^ready_guard_behind_base: .*/ready_guard_behind_base: never/' "$ov" && rm -f "$ov.bak"
echo 'mission_control_tick_cadence: 5m' >>"$ov"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && grep -qF "kept mission control's writes in $sup" <<<"$log" && ok "reports the kept writes" || ko "reports the kept writes ($log)"
grep -qx 'program_alpha_duties: \[a, b\]' "$ov" && ok "a rewritten program key survives" || ko "a rewritten program key survives"
grep -qx 'mission_control_tick_cadence: 5m' "$ov" && ok "an added knob survives" || ko "an added knob survives"
grep -q '^program_alpha_home:' "$ov" && ko "a removed key came back" || ok "a removed key stays removed"
grep -qx 'ready_guard_behind_base: conflict-only' "$ov" && ok "any other hand edit is replaced from the item" || ko "any other hand edit is replaced"
if [ "$(grep -v '^#' "$sup")" = $'program_alpha_duties: [a, b]\nmission_control_tick_cadence: 5m\nremove program_alpha_home' ]; then
  ok "the supplement holds exactly mission control's changes, in order"
else
  ko "the supplement holds mission control's changes ($(cat "$sup"))"
fi
[ "$(mode_of "$sup")" = 600 ] && ok "supplement at 0600" || ko "supplement at 0600"
grep -q 'ready_guard' "$sup" && ko "a non-mission-control key was harvested" || ok "no other key is harvested"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -q '^OK:' <<<"$log" && ok "a settled render prints OK" || ko "a settled render prints OK ($log)"
# The item gains a program key mission control never saw: not a removal.
block_item $'mission_control_programs: [alpha]\nprogram_alpha_duties: [a]\nprogram_alpha_home: /h\nprogram_alpha_spec_root: /s'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'program_alpha_spec_root: /s' "$ov" && ok "a key new in the item lands" || ko "a key new in the item lands ($log)"
grep -qx 'program_alpha_duties: \[a, b\]' "$ov" && ok "the kept write still wins over the item" || ko "the kept write still wins over the item"
# The operator copies the changes into the item: each entry drops, then the file.
block_item $'mission_control_programs: [alpha]\nprogram_alpha_duties: [a, b]\nprogram_alpha_home: /h\nprogram_alpha_spec_root: /s'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'program_alpha_duties: \[a, b\]' "$sup" && ko "an entry the item matches stayed" || ok "an entry the item matches drops out"
grep -qx 'remove program_alpha_home' "$sup" && ok "a removal the item still contradicts stays" || ko "a removal the item still contradicts stays ($(cat "$sup"))"
block_item $'mission_control_programs: [alpha]\nprogram_alpha_duties: [a, b]\nprogram_alpha_spec_root: /s\nmission_control_tick_cadence: 5m'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && [ ! -e "$sup" ] && grep -qF "removed $sup" <<<"$log" && ok "a supplement the item fully matches is removed" || ko "a fully matched supplement is removed ($log)"
cmp -s "$ov" "$snap" && ok "the snapshot follows the output" || ko "the snapshot follows the output"
# Mission control also writes fleet allocation and orchestration knobs; they
# are carried like its own keys, and the host-wide bound stays the item's.
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
sup="$HOME/.config/dotfiles/planwright-overlay.supplement.yml"
block_item $'mission_control_programs: [alpha]'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
printf '%s\n' 'fleet_cap_opus: 100' 'fleet_usage_weekly_downshift: 90' 'fleet_usage_weekly_defer_all: 100' \
  'orchestrate_fast_forward_primary: true' 'fleet_host_max_live_workers: 99' >>"$ov"
sed -i.bak 's/^fleet_compute_host: .*/fleet_compute_host: elsewhere/' "$ov" && rm -f "$ov.bak"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
for kv in 'fleet_cap_opus: 100' 'fleet_usage_weekly_downshift: 90' 'fleet_usage_weekly_defer_all: 100' 'orchestrate_fast_forward_primary: true'; do
  grep -qxF "$kv" "$ov" && grep -qxF "$kv" "$sup" && ok "a locally held ${kv%%:*} survives the render" || ko "a locally held ${kv%%:*} survives the render ($log)"
done
grep -q '^fleet_host_max_live_workers: 99' "$ov" && ko "the host-wide bound was carried" || ok "the host-wide bound still comes from the item and the machine file"
grep -qx 'fleet_compute_host: mac' "$ov" && ok "another fleet key is still replaced from the item" || ko "another fleet key is replaced from the item"
grep -qx 'fleet_host_max_live_workers: 8' "$ov" && ! grep -q 'fleet_host_max_live_workers' "$sup" \
  && ok "the bound is the template's and never enters the supplement" || ko "the bound is the template's ($(cat "$sup"))"
# Removing a carried key records a removal; a supplement line for one is applied.
sed -i.bak '/^fleet_cap_opus:/d' "$ov" && rm -f "$ov.bak"
OP_RENDER_ACCEPT_REMOVALS=1 run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && ! grep -q '^fleet_cap_opus:' "$ov" && ! grep -q 'fleet_cap_opus' "$sup" \
  && ok "an accepted removal of a carried fleet key is honoured" || ko "removal of a carried fleet key ($log)"
printf 'fleet_cap_sonnet: 80\nremove orchestrate_fast_forward_primary\n' >>"$sup"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && grep -qx 'fleet_cap_sonnet: 80' "$ov" && ! grep -q '^orchestrate_fast_forward_primary:' "$ov" \
  && ok "supplement lines for carried fleet keys are applied" || ko "supplement lines for carried fleet keys ($log)"
for bad in fleet_host_max_live_workers fleet_usage_session_x orchestrate_fast_forward_primary_x fleet_cap_ fleet_usage_weekly_ mission_control_ program_; do
  printf '%s: 5\n' "$bad" >"$sup"
  run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
  expect_failed "a supplement setting $bad" "is not a \`key: value\` or \`remove <key>\` line"
done
# An older backup of the overlay put back after a render must not turn the
# writes the supplement keeps into removals.
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
sup="$HOME/.config/dotfiles/planwright-overlay.supplement.yml"
snap="$HOME/.config/dotfiles/planwright-overlay.rendered"
block_item $'mission_control_programs: [alpha]\nprogram_alpha_duties: [a]'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
cp "$ov" "$sandbox/backup"
echo 'mission_control_tick_cadence: 5m' >>"$ov"
sed -i.bak 's/^program_alpha_duties: .*/program_alpha_duties: [a, b]/' "$ov" && rm -f "$ov.bak"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
cp "$sup" "$sandbox/sup.before"
cp "$snap" "$sandbox/snap.before"
cp "$sandbox/backup" "$ov"
cp "$ov" "$sandbox/ov.before"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -ne 0 ] && grep -qF 'mission_control_tick_cadence' <<<"$log" && grep -qF 'OP_RENDER_ACCEPT_REMOVALS' <<<"$log" \
  && ok "a restored overlay is refused, naming the key and the way out" || ko "a restored overlay is refused ($rc $log)"
cmp -s "$sup" "$sandbox/sup.before" && cmp -s "$snap" "$sandbox/snap.before" && cmp -s "$ov" "$sandbox/ov.before" \
  && ok "a refused restore writes nothing" || ko "a refused restore writes nothing"
grep -q '^remove ' "$sup" && ko "the restore became a remove entry" || ok "the restore recorded no remove entry"
cp "$snap" "$ov"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && grep -qx 'mission_control_tick_cadence: 5m' "$ov" && grep -qx 'program_alpha_duties: \[a, b\]' "$ov" \
  && ok "putting the snapshot back recovers every kept write" || ko "recovery from the snapshot ($log)"
# Only the value 1 accepts removals.
cp "$ov" "$sandbox/ov.before"
sed -i.bak '/^mission_control_tick_cadence:/d' "$ov" && rm -f "$ov.bak"
OP_RENDER_ACCEPT_REMOVALS=false run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -ne 0 ] && ok "a value other than 1 does not accept removals" || ko "a value other than 1 does not accept removals ($log)"
# A removal the operator really made after a clean render is still honoured.
sed -i.bak '/^mission_control_tick_cadence:/d' "$ov" && rm -f "$ov.bak"
OP_RENDER_ACCEPT_REMOVALS=1 run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && ! grep -q '^mission_control_tick_cadence:' "$ov" && ! grep -q 'mission_control_tick_cadence' "$sup" \
  && ok "an accepted removal is honoured" || ko "an accepted removal is honoured ($log)"
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
sup="$HOME/.config/dotfiles/planwright-overlay.supplement.yml"
snap="$HOME/.config/dotfiles/planwright-overlay.rendered"
block_item $'mission_control_programs: [alpha]\nprogram_alpha_duties: [a]\nprogram_alpha_home: /h'
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
sed -i.bak '/^program_alpha_home:/d' "$ov" && rm -f "$ov.bak"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && grep -qx 'remove program_alpha_home' "$sup" \
  && ok "a removal after a clean render, of an item key, is still recorded" || ko "removal of an item key ($log)"
# A supplement line for any other key would let a local file override the item.
printf 'ready_guard_behind_base: never\n' >"$sup"
cp "$ov" "$sandbox/before"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a supplement setting another key" "is not a \`key: value\` or \`remove <key>\` line"
cmp -s "$ov" "$sandbox/before" && ok "a refused supplement writes nothing" || ko "a refused supplement writes nothing"
# An unreadable supplement must not read as an empty one.
printf 'mission_control_guidance: expert\n' >"$sup"
chmod 000 "$sup"
if [ -r "$sup" ]; then
  echo "  skip: an unreadable supplement (this user reads mode 000)"
else
  run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
  expect_failed "an unreadable supplement" "could not read $sup"
fi
chmod 600 "$sup"
rm -f "$sup"
ln -s "$sandbox/before" "$sup"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a symlinked supplement" "it is a symlink"
rm -f "$sup"
# Without a snapshot nothing tells a write from an old value, so none is kept.
rm -f "$snap"
echo 'mission_control_guidance: expert' >>"$ov"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
[ "$rc" -eq 0 ] && ! grep -qx 'mission_control_guidance: expert' "$ov" && [ ! -e "$sup" ] && [ -f "$snap" ] \
  && ok "no snapshot: nothing harvested, the snapshot written" || ko "no snapshot: nothing harvested ($log)"
# A write landing between the harvest and the rename must not be overwritten.
# The shim makes every cksum call differ, as a write in between would.
printf '#!/bin/sh\necho "$$"\n' >"$sandbox/bin/cksum" && chmod +x "$sandbox/bin/cksum"
# A hand edit to another key makes the render replace the output.
sed -i.bak 's/^ready_guard_behind_base: .*/ready_guard_behind_base: never/' "$ov" && rm -f "$ov.bak"
echo 'mission_control_guidance: guided' >>"$ov"
cp "$ov" "$sandbox/before"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "the overlay changing during the render" "changed while it was rendered"
cmp -s "$ov" "$sandbox/before" && ok "a concurrent write is left in place" || ko "a concurrent write is left in place"
[ -e "$sup" ] && ko "a refused render still wrote the supplement" || ok "a refused render writes no supplement"
rm -f "$sandbox/bin/cksum"
# A text template other than the overlay never touches either file.
item_from 'orgs=AcmeCo'
run "$orgs_tpl" dotfiles-git-work-orgs "$sandbox/orgs"
rm -f "$snap"
run "$orgs_tpl" dotfiles-git-work-orgs "$sandbox/orgs2"
[ "$rc" -eq 0 ] && [ -f "$sandbox/orgs2" ] && [ ! -e "$snap" ] && [ ! -e "$sup" ] \
  && ok "another template writes neither file" || ko "another template writes neither file ($log)"

echo "29. --work-account: the main item from the work account, never a personal fallback"
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
item_from 'flight_pr_hosts=[personal]' 'mission_control=mission_control_programs: [personal-only]'
export OP_STUB_WORK_ITEM="$sandbox/work-item.json"
printf '%s\n' 'flight_pr_hosts=[work]' 'mission_control=mission_control_programs: [work-only]' | to_item "$OP_STUB_WORK_ITEM"
export DOTFILES_OP_WORK_ACCOUNT=work.example.com DOTFILES_OP_WORK_VAULT="Work Vault" DOTFILES_OP_WORK_ITEM=work-item
export OP_SERVICE_ACCOUNT_TOKEN="ops_teststubtoken123"
run --work-account "$overlay_tpl" dotfiles-planwright-overlay-work "$ov"
unset OP_SERVICE_ACCOUNT_TOKEN
[ "$rc" -eq 0 ] && ok "renders from the work item" || ko "renders from the work item ($log)"
grep -qx 'mission_control_programs: \[work-only\]' "$ov" 2>/dev/null && grep -qx 'flight_pr_hosts: \[work\]' "$ov" \
  && ok "the work item's values land" || ko "the work item's values land ($(cat "$ov" 2>/dev/null))"
grep -q 'personal' "$ov" 2>/dev/null && ko "a personal value reached the work render" || ok "no personal value in the work render"
[ "$(cat "$OP_STUB_ARGV")" = 'item get dotfiles-planwright-overlay-work --vault Work Vault --account work.example.com --format json --reveal' ] \
  && ok "one read, of the named item, in the work account and vault" || ko "the reads ($(cat "$OP_STUB_ARGV"))"
awk -F '\t' '$1 != "" { bad = 1 } END { exit bad }' "$OP_STUB_ARGV.calls" \
  && ok "no token on the work read" || ko "the token reached the work read"
unset DOTFILES_OP_WORK_ACCOUNT DOTFILES_OP_WORK_VAULT DOTFILES_OP_WORK_ITEM
rm -f "$ov"
: >"$OP_STUB_ARGV"
run --work-account "$overlay_tpl" dotfiles-planwright-overlay-work "$ov"
expect_failed "--work-account with no work source" "--work-account needs DOTFILES_OP_WORK_ACCOUNT"
[ -s "$OP_STUB_ARGV" ] && ko "no work source: op was still called" || ok "no work source: refused before any op call"
[ -e "$ov" ] && ko "no work source: a file was written" || ok "no work source: nothing written"
export DOTFILES_OP_WORK_ACCOUNT=work.example.com DOTFILES_OP_WORK_VAULT="Work Vault"
run --work-account "$overlay_tpl" dotfiles-planwright-overlay-work "$ov"
expect_failed "--work-account with a partial work source" "must be set together or not at all"
export DOTFILES_OP_WORK_ITEM=work-item OP_STUB_FAIL_WORK=1
run --work-account "$overlay_tpl" dotfiles-planwright-overlay-work "$ov"
unset OP_STUB_FAIL_WORK
expect_failed "a failing work read" "reading the item argument from the work account"
grep -c -- '--account' "$OP_STUB_ARGV" | grep -qx 1 && ! grep -qv -- '--account' "$OP_STUB_ARGV" \
  && ok "a failing work read never falls back to the personal vault" || ko "a failing work read fell back ($(cat "$OP_STUB_ARGV"))"
unset DOTFILES_OP_WORK_ACCOUNT DOTFILES_OP_WORK_VAULT DOTFILES_OP_WORK_ITEM

echo "30. the live-worker bound is per machine"
new_sandbox
ov="$HOME/.claude/plugins/data/planwright-planwright/overlay/planwright.yml"
bound="$HOME/.config/dotfiles/fleet-max-live-workers"
item_from 'flight_pr_hosts=[github.com/acme]' mission_control=
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'fleet_host_max_live_workers: 8' "$ov" 2>/dev/null && ok "no machine-local file: the shared default of 8" || ko "default bound ($log)"
printf '10\n' >"$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'fleet_host_max_live_workers: 10' "$ov" 2>/dev/null && ! grep -qx 'fleet_host_max_live_workers: 8' "$ov" \
  && ok "machine-local 10 replaces the default" || ko "machine-local 10 ($log)"
grep -qx 'fleet_compute_host: mac' "$ov" && ok "other lines untouched" || ko "other lines untouched"
: >"$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'fleet_host_max_live_workers: 8' "$ov" 2>/dev/null && ok "an empty file counts as absent" || ko "empty file ($log)"
for bad in 0 007 07 +5 100 ten 8.5 -3 '1 0'; do
  printf '%s\n' "$bad" >"$bound"
  run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
  expect_failed "malformed bound '$bad'" "must hold one whole number from 1 to 99"
done
for good in 1 99; do
  printf '%s\n' "$good" >"$bound"
  run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
  grep -qx "fleet_host_max_live_workers: $good" "$ov" 2>/dev/null && ok "boundary bound $good is accepted" || ko "boundary bound $good ($log)"
done
printf '  12 \n' >"$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'fleet_host_max_live_workers: 12' "$ov" 2>/dev/null && ok "surrounding whitespace is ignored" || ko "surrounding whitespace ($log)"
printf '10\r\n' >"$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
grep -qx 'fleet_host_max_live_workers: 10' "$ov" 2>/dev/null && ok "a CRLF line ending is ignored" || ko "CRLF bound ($log)"
printf '10\n20\n' >"$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a two-line bound file" "must hold one whole number from 1 to 99"
if [ "$(id -u)" -ne 0 ]; then
  printf '10\n' >"$bound"
  chmod 000 "$bound"
  run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
  expect_failed "an unreadable bound file" "could not read"
  chmod 600 "$bound"
fi
rm -f "$bound"
mkdir "$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a directory at the bound path" "not a regular file"
rmdir "$bound"
grep -qx 'fleet_host_max_live_workers: 10' "$ov" 2>/dev/null && ok "a refused bound leaves the live file alone" || ko "live file after refusal"
rm -f "$bound"
ln -s "$sandbox/missing" "$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a dangling symlinked bound file" "it is a symlink"
rm -f "$bound"
printf '10\n' >"$sandbox/real"
ln -s "$sandbox/real" "$bound"
run "$overlay_tpl" dotfiles-planwright-overlay "$ov"
expect_failed "a symlinked bound file" "it is a symlink"
rm -f "$bound"
printf 'flight_pr_hosts: {{ op://__OP_VAULT__/__OP_ITEM__/flight_pr_hosts }}\n' >"$sandbox/tpl/planwright.yml.tpl"
printf '10\n' >"$bound"
run "$sandbox/tpl/planwright.yml.tpl" dotfiles-planwright-overlay "$sandbox/ov.yml"
expect_failed "a template with no bound line" "no fleet_host_max_live_workers line"

echo "31. the Claude settings fragment: allow rules and the auto mode environment from the work item, nothing else"
new_sandbox
frag_tpl="$repo/roles/claude/files/claude-settings-work.json.tpl"
frag="$HOME/.config/dotfiles/claude-settings-work.json"
export OP_STUB_WORK_ITEM="$sandbox/work-item.json"
export DOTFILES_OP_WORK_ACCOUNT=work.example.com DOTFILES_OP_WORK_VAULT="Work Vault" DOTFILES_OP_WORK_ITEM=work-item
# settings_item <allow> <environment>: the stubbed work item's fields.
settings_item() {
  printf '%s\n' "claude_permissions_allow=$1" "claude_automode_environment=$2" | to_item "$OP_STUB_WORK_ITEM"
}
allow='["mcp__work__read","Bash(ls:*)"]'
environment='["second entry","first entry"]'
settings_item "$allow" "$environment"
run --work-account "$frag_tpl" work-item "$frag"
[ "$rc" -eq 0 ] && [ "$(jq -cS . "$frag" 2>/dev/null)" = "{\"autoMode\":{\"environment\":$environment},\"permissions\":{\"allow\":$allow}}" ] \
  && ok "renders both lists typed" || ko "renders both lists typed ($log, $(jq -c . "$frag" 2>/dev/null))"
[ "$(mode_of "$frag")" = 600 ] && ok "fragment written at 0600" || ko "fragment mode $(mode_of "$frag")"
settings_item "$allow" ""
run --work-account "$frag_tpl" work-item "$frag"
[ "$rc" -eq 0 ] && [ "$(jq -c . "$frag")" = "{\"permissions\":{\"allow\":$allow}}" ] \
  && ok "an empty environment field leaves autoMode out" || ko "an empty environment field ($log)"
settings_item "" "$environment"
run --work-account "$frag_tpl" work-item "$frag"
[ "$rc" -eq 0 ] && [ "$(jq -c . "$frag")" = "{\"autoMode\":{\"environment\":$environment}}" ] \
  && ok "an empty allow field leaves permissions out" || ko "an empty allow field ($log)"
settings_item "" ""
run --work-account "$frag_tpl" work-item "$frag"
[ "$rc" -eq 0 ] && [ "$(jq -c . "$frag")" = '{}' ] && ok "empty fields render an empty fragment" || ko "empty fields ($log)"
settings_item "$allow" "$environment"
run --work-account "$frag_tpl" work-item "$frag"
cp "$frag" "$sandbox/frag-full"
for bad in '"mcp__work__read"|permissions.allow: must be a list of rules' '{"allow":[]}|permissions.allow: must be a list of rules' \
  '[""]|permissions.allow[0]: must be a non-empty string' '["  "]|permissions.allow[0]: must be a non-empty string' \
  '[1]|permissions.allow[0]: must be a non-empty string'; do
  settings_item "${bad%%|*}" "$environment"
  run --work-account "$frag_tpl" work-item "$frag"
  expect_failed "an allow value of ${bad%%|*}" "${bad#*|}"
done
# Whether blank text parses as null or is an error depends on the jq version, so
# that case checks only that the refusal names the environment.
for bad in '"first entry"|autoMode.environment: must be a list' '{"environment":[]}|autoMode.environment: must be a list' \
  'null|autoMode.environment: must be a list' 'false|autoMode.environment: must be a list' \
  '[""]|autoMode.environment[0]: must be a non-empty string' '["first entry","  "]|autoMode.environment[1]: must be a non-empty string' \
  '[1]|autoMode.environment[0]: must be a non-empty string' '   |environment' \
  'first entry|claude_automode_environment does not hold valid JSON'; do
  settings_item "$allow" "${bad%%|*}"
  run --work-account "$frag_tpl" work-item "$frag"
  expect_failed "an environment value of '${bad%%|*}'" "${bad#*|}"
done
cmp -s "$sandbox/frag-full" "$frag" && [ "$(mode_of "$frag")" = 600 ] \
  && ok "refused renders left the previous fragment alone" || ko "a refused render touched the fragment"
settings_item "$allow" '[]'
run --work-account "$frag_tpl" work-item "$frag"
[ "$rc" -eq 0 ] && [ "$(jq -c '.autoMode' "$frag")" = '{"environment":[]}' ] \
  && ok "an empty list renders, for the merge to ignore" || ko "an empty environment list ($log)"
settings_tpl="$sandbox/tpl/claude-settings-work.json.tpl"
for extra in '{"autoMode": {"allow": ["x"]}}|autoMode.allow: only environment may be set' \
  '{"autoMode": {"soft_deny": ["x"]}}|autoMode.soft_deny: only environment may be set' \
  '{"autoMode": {"other": ["x"]}}|autoMode.other: only environment may be set' \
  '{"autoMode": "x"}|autoMode: must be an object' '{"hooks": {"x": 1}}|unknown top-level field hooks' \
  '{"permissions": {"defaultMode": ["x"]}}|permissions.defaultMode: only allow and deny may be set'; do
  printf '%s\n' "${extra%%|*}" >"$settings_tpl"
  run --work-account "$settings_tpl" work-item "$sandbox/extra.json"
  expect_failed "a template holding ${extra%%|*}" "${extra#*|}"
  [ ! -e "$sandbox/extra.json" ] || ko "a refused template still wrote its output"
done
# An item that has the rules but not yet the environment field: the run fails
# naming the field, and neither the rendered rules nor the live list is lost,
# whether or not an earlier render already carried a list.
printf '%s\n' '{}' >"$sandbox/tracked.json"
for before in "" "$environment"; do
  settings_item "$allow" "$before"
  run --work-account "$frag_tpl" work-item "$frag"
  cp "$frag" "$sandbox/frag-before"
  printf 'claude_permissions_allow=%s\n' '["mcp__work__read"]' | to_item "$OP_STUB_WORK_ITEM"
  run --work-account "$frag_tpl" work-item "$frag"
  expect_failed "no environment field, rendered before as '$before'" "the item has no field claude_automode_environment"
  cmp -s "$sandbox/frag-before" "$frag" && ok "a missing field leaves the fragment in place" || ko "a missing field changed the fragment"
  printf '%s\n' '{"autoMode":{"environment":["set by hand"]}}' >"$sandbox/live.json"
  "$repo/scripts/claude-settings-merge.sh" "$sandbox/live.json" "$sandbox/tracked.json" "$frag" >"$sandbox/merge.log" 2>&1 || true
  [ "$(jq -cS '{autoMode, permissions}' "$sandbox/live.json")" = "{\"autoMode\":{\"environment\":${before:-[\"set by hand\"]}},\"permissions\":{\"allow\":$allow}}" ] \
    && ok "the next merge keeps the rules and a list" || ko "the merge after a missing field ($(cat "$sandbox/merge.log" "$sandbox/live.json"))"
done
run --work-account "$frag_tpl" work-item "$sandbox/first.json"
[ "$rc" -ne 0 ] && [ ! -e "$sandbox/first.json" ] && ok "a first render with a missing field writes nothing" || ko "a first render with a missing field ($log)"
printf 'claude_automode_environment=%s\n' "$environment" | to_item "$OP_STUB_WORK_ITEM"
run --work-account "$frag_tpl" work-item "$frag"
expect_failed "a work item without the allow field" "the item has no field claude_permissions_allow"
cmp -s "$sandbox/frag-before" "$frag" && ok "a missing allow field leaves the fragment in place" || ko "a missing allow field changed the fragment"
unset DOTFILES_OP_WORK_ACCOUNT DOTFILES_OP_WORK_VAULT DOTFILES_OP_WORK_ITEM

echo
echo "op-render: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
