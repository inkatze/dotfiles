# Machine-local files under `~/.config/dotfiles/`

Rationale behind the machine-local table in the repo-root `CLAUDE.md`. None
lives in the repo, because this repo is public. Ansible writes only the osx
health role's `pushover-credentials` and the files rendered or synced from
1Password (below); the rest are written by hand or by the skill that reads them.

## Why each kind is untracked

- **`code-review-egress.json`** is a per-machine consent record: it enumerates
  repos (employer and third-party names) this machine has approved for upload
  to an external model provider or review vendor. The skills write it
  read-modify-write under a lock directory, at 0600. Revoking an approval is
  deleting its key while no review is running; stopping all uploads of a repo
  means deleting the bare `owner/repo` key and every
  `reviewer:<name>:owner/repo` key for it. The failure cases are spelled out in
  `roles/claude/files/skills/review-shared/egress.md`.
- **`slack-users.json`** is not a secret, but it holds other people's
  identities, which are not this repo's to publish.
- **`op-service-account-token`** is the only secret you provide by hand
  (`pushover-credentials` is Ansible-written). It exists because the
  1Password desktop integration authorizes per calling process: fine in a
  long-lived terminal, useless under Ansible (a fresh process per task), and
  impossible during a headless boot with no app to approve anything.
- **The identifier file** names the external projects and organizations that
  must not reach committed files; it exists so the check can run without the
  public repo carrying the names it checks for.
- **The instruction inventory directory** is the dated audit snapshot the
  `specs/claude-instructions` tasks read; it carries private-repo detail, so
  the directory is 0700 and its files 0600.

## Rendered from 1Password

`bot-review.json`, `sibling-repos.json` and planwright's adopter overlay
config (`~/.claude/plugins/data/planwright-planwright/overlay/planwright.yml`)
are rendered by `scripts/op-render.sh` from committed templates and the items
`dotfiles-bot-review`, `dotfiles-sibling-repos` and
`dotfiles-planwright-overlay`, through `roles/claude/tasks/op-render.yml`.
Those tasks sit behind the same `op` probe and CI guard as the Gemini key
sync and run last in the claude role, so on a host with `op` a missing item
fails the play rather than degrading, after every other task has run. The
renderer validates each file before it lands (the review config against
`roles/claude/files/skills/bot-review/config-schema.jq`), refuses a `steps_`
key in the overlay since a step list is a per-repository decision, and
overwrites a hand-written file at its output: carry anything worth keeping
into the item before the first run. The Claude work settings fragment is
rendered by the same tasks but only on a host with an `op-work-item` file
(described below).

The overlay is the one exception, for its carried keys: the ones mission
control writes (`mission_control_*` and `program_*`, which planwright's
`mc-config.sh` writes) and the fleet allocation and orchestration knobs it
adjusts (`fleet_cap_*`, `fleet_usage_weekly_*` and
`orchestrate_fast_forward_primary`). The `mc_owned_key` function in
`scripts/op-render.sh` is the list. The host-wide bound
`fleet_host_max_live_workers` is deliberately outside it, since the item and
the machine file below own it. The overlay's header deliberately avoids the
phrases planwright's `docs/overlays.md` lists as marking a file managed elsewhere,
since mission control refuses every write to a file whose header has one.
Each render compares the live file with `planwright-overlay.rendered`, its
snapshot of what the last render wrote, keeps each carried key mission
control changed, added or removed since in `planwright-overlay.supplement.yml`
(`key: value` lines, and `remove <key>` for a removal), and applies that
supplement over the item. An entry the item comes to match drops out, and
the file goes once it is empty, so copying a change into the item's
`mission_control` field retires a program entry; the fleet and orchestration
knobs have no item field, so they stay until a line is deleted, which drops
the key and leaves planwright's own default in force. Deleting a line works
for any entry; for a `mission_control_*` or `program_*` key the item's or the template's
value then applies. Any other key in the supplement fails the render, and with no
snapshot (a first run) nothing is kept. Both files are 0600 and must be
regular files. A key the supplement keeps that has gone from the live
file since the last render is ambiguous: mission control may have removed
it, or an older backup of the overlay may have been restored. The render
refuses, writes nothing and names the keys; copy the snapshot over the
live overlay to undo a restore, or run again with
`OP_RENDER_ACCEPT_REMOVALS=1` to record the removal. Deleting the
snapshot loses mission control's writes since the last render. A render and a mission-control write are not fully
serialized: the render refuses to replace an overlay that changed since it
read it, but a write landing in the instant between that check and the
rename is lost.

`fleet-max-live-workers` sets the host-wide live-worker bound
(`fleet_host_max_live_workers`) for one machine. The overlay template carries
the shared default; when this file holds one line with a whole number from
1 to 99, written without leading zeros (surrounding whitespace and trailing
blank lines ignored), the
renderer substitutes it for that line's value, and an empty, blank or absent
file keeps the template's. Any other content, a symlink or a non-regular file
fails the render. It needs no 1Password item of its own and is applied before
the supplement, which only carries the carried keys above.
On a machine that runs more workers, write it once with
`mkdir -p ~/.config/dotfiles; echo 10 > ~/.config/dotfiles/fleet-max-live-workers`;
the next playbook run that renders the overlay applies it. It has no row in the
repo-root table; this section is its record.

`git-work-orgs` is rendered the same way from the item
`dotfiles-git-work-orgs` (field `orgs`, owner names separated by whitespace),
by a task in the git role rather than the claude role, because the git role
reads it and runs first. It only runs where `git-work-email` is set.

An item must hold every field its template references. A field left empty
drops its key, and a reviewer entry whose fields are all empty drops out, so a
host that does not run Copilot leaves the `copilot_` fields blank. A JSON
template's reference ending in `| json` takes the field's value as JSON (a
list, a map or a boolean) rather than a string. A text template refuses a
value holding a line break, except in the overlay template, where a line
holding only a reference expands to the field's lines, each still checked as
a flat key: value line: mission control's program settings arrive this way,
from the item's `mission_control` field, because their key names would
otherwise publish private repository names. A key such a field sets that the
template also sets replaces the template's line, at its position, so the
overlay carries each key once; a key repeated within the field, or left
repeated by any other route, fails the render. The review template's `cli`
blocks are literal, since they describe how to run a local CLI rather than the
hosted bot's mechanics, so a rendered config carries them as committed, except
that an empty list or map in one drops like any other.

A JSON template can also reference a second item, as
`{{ op://__OP_WORK_VAULT__/__OP_WORK_ITEM__/<field> }}`: the review
template's `work-review` entry, a reviewer only work machines run, draws on it
alone. `op-work-item` holds `KEY=value` lines for
`DOTFILES_OP_WORK_ACCOUNT`, `DOTFILES_OP_WORK_VAULT` and
`DOTFILES_OP_WORK_ITEM`, which `scripts/playbook.sh` exports unless all three
are already exported (export them yourself for a direct `op-render.sh` run,
or one through `ansible-playbook` alone, which otherwise drops the entry).
A partial export, a file that is a symlink, not mode 600 or 400, owned by
another user or carrying an ACL (as the token file is held to), a missing,
repeated or unknown key, and a value that is not a plain 1Password name each
refuse the run, without echoing the line.
The renderer then reads that item with `op --account`, through the desktop
app rather than the service-account token, which cannot reach another
account; with neither the file nor the three variables exported, every such
reference resolves empty and the entry drops out. The file names an employer's account, so it stays untracked.

A host listed in `claude_planwright_overlay_work_hosts`
(`roles/claude/defaults/main.yml`) renders the overlay from its own item,
`dotfiles-planwright-overlay-<alias>`, which `op-render.sh --work-account`
reads from the account and vault `op-work-item` names (the item it names is
for the review template and plays no part here). Its program settings
therefore never sit in the shared item the other hosts render, and a listed
host with no `op-work-item` fails the play rather than render the shared
item's programs. Create that item, with the same `flight_pr_hosts` and
`mission_control` fields, before the host's first run after joining the list.

`claude-settings-work.json` holds the Claude settings only work machines carry,
which must not reach the tracked `settings.json`: permission rules (read-only
work MCP tools, say) and auto mode's `autoMode.environment` list.
`op-render.sh --work-account` renders it from these fields of the item
`op-work-item` names: `claude_permissions_allow` (a JSON list of rules) and
`claude_automode_environment` (a JSON list of strings, in which the literal
entry `"$defaults"` keeps Claude Code's
[built-in entries](https://code.claude.com/docs/en/auto-mode-config) beside
yours). `scripts/claude-settings-merge.sh` applies the fragment to the live
settings and refuses one carrying anything but `permissions.allow`,
`permissions.deny` and `autoMode.environment`.

A field may be empty, but an item without one of them fails the play, naming
the field. The fragment then stays as it was and the merge keeps applying it,
but no change to either field lands, and a fresh machine gets no fragment at
all. So give the item both fields before the host's next run. A host with no
`op-work-item` file skips the render, though a fragment already there keeps
applying until deleted, and what it applied stays: on a host that stops being a
work host, delete the fragment first, then its rules and the environment list
from `~/.claude/settings.json` by hand. A checkout older than the environment list refuses a
fragment that carries it, so delete the fragment before running one.

The environment list replaces the live one on every run, so change it in the
field, not in `~/.claude/settings.json`; the other `autoMode` keys there are
left alone. An empty field or an empty list (`[]`) changes nothing, so a slip in
the item never clears a working list; to withdraw your entries, set the field to
`["$defaults"]`, which replaces them on the next run of each machine that renders it. Anything that
is neither empty nor a JSON list of non-blank strings, blank text included,
fails the render with a message.

The permission rules are a union, which only adds: a rule removed from the
field (or from the tracked file) stays in each live `~/.claude/settings.json`
until deleted there by hand, which is how a revoked rule is withdrawn. A rule
added by hand on a work machine is kept by the merge there, but belongs in the
field too, or a fresh machine never gets it.

`cubic-api-key` is synced by `scripts/op-key-sync.sh` from the `credential`
field of the `dotfiles-cubic-api-key` item (category API Credential), through a
task in the same file and behind the same guards. It is a raw key, not a
rendered template, so it gets its own script: written at 0600, a blank value
or one holding any whitespace refused, an existing file at any mode but 600
or 400 refused rather than tightened (if others could read it, the fix is a
rotation), and a directory someone else owns, or that other users or any
group but one named after you can write, refused (a shared primary group such
as macOS's `staff` counts as anyone's). No login or interactive shell exports
it; `/panel-review`'s `reviewer:cubic` backend reads it through the entry's
`cli.env_files` and hands it to the CLI on a pipe, never an argv.

## The service account

- **Service accounts cannot access the Personal or Private vault.** Every item
  that needs the token (`dotfiles-lan-ssh`, the Gemini and cubic.dev API
  keys and the three rendered items above) therefore lives in the
  `Dotfiles Service Account` vault, which is every script's default. One
  file on the headless host thereby reaches the LAN ssh topology, the
  billable API keys and the private review configuration; splitting the
  sensitive items onto their own service account is the move if that stops
  being an acceptable trade.
- **Moving an item into that vault reassigns its id.** That only matters for
  `scripts/claude-gemini-auth-sync.sh`, which addresses its item by id;
  `scripts/ssh-lan-config-sync.sh` addresses its item by name.
- **Every script that reads 1Password with it resolves the token through
  `scripts/op-token.sh`**, tested by `scripts/op-token-test.sh` through
  `scripts/ssh-lan-config-sync.sh` and `scripts/claude-gemini-auth-sync.sh`,
  so a fix to the checks lands everywhere. Its
  `resolve_op_token` refuses a file that is a symlink, is not regular, is
  not mode 0600 or 0400, is owned by another user or carries an ACL, and a value that is blank or holds anything outside
  the token character set (NUL bytes included). An already-exported
  `OP_SERVICE_ACCOUNT_TOKEN` takes precedence, so CI can supply one without
  the file existing; an exported empty one is treated as absent.

To rotate, write the new token straight to a file so it never reaches a
terminal (it is shown exactly once), then move it into place. Replace
`NEW_ACCOUNT_NAME` with the new service account's name:

```sh
(umask 077; op service-account create NEW_ACCOUNT_NAME \
  --vault 'Dotfiles Service Account':read_items --raw \
  >~/.config/dotfiles/op-service-account-token.new) &&
  mv ~/.config/dotfiles/op-service-account-token.new \
    ~/.config/dotfiles/op-service-account-token
```

Re-run the syncs that use it; once they pass, revoke the old service account
on 1Password.com, since the CLI cannot delete one.

## `runner-repos`

Optional, read by `roles/osx/tasks/offload-runner.yml` on the offload host:
extra `owner/repo` names (one per line, `#` comments) to register a runner
for, beyond `osx_runner_repos` in the role defaults. It exists so private
repository names stay out of this public repo. Written by hand.
