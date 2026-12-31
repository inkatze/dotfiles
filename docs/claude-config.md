# Claude config: output style, status line, settings merge

Rationale behind the "How Claude config is materialized" and "Permissions"
rules in the repo-root `CLAUDE.md`.

## The `compact` output style

Claude Code ships `Default`, `Proactive`, `Explanatory` and `Learning`;
`outputStyle: compact` in the tracked `settings.json` resolves against
`roles/claude/files/output-styles/compact.md` and silently falls back to the
default if that symlink is missing.

The file sets `keep-coding-instructions: true`, which is load-bearing: a
custom style *replaces* Claude Code's built-in software engineering
instructions unless that field is set, so dropping it would trade verbosity
for every default about scoping changes, writing comments, and verifying work.

Output style is part of the system prompt and is read once per session, so a
change needs `/clear` or a new session. Picking a style through `/config`
writes `outputStyle` to the project-level `.claude/settings.local.json`,
which wins over this repo's global value for that project.

## The status line

`statusLine` runs `roles/claude/files/scripts/statusline.sh`, which prints the
directory, git branch, model and context usage on its own row. It supplements
Claude Code's own "context left until auto-compact" warning, which cannot be
moved or turned off from here. The line stays blank in a folder whose trust
dialog has not been accepted, and when `disableAllHooks` is true.

Each refresh also mirrors the session's `rate_limits` object to
`${XDG_CACHE_HOME:-~/.cache}/claude-usage/rate-limits.json`, replaced by
rename so a reader never sees a partial file, for tools that pace on account
usage. Only a refreshing status line writes it, so it goes stale while no
session is open (or every open one sits where the line stays blank): readers
judge freshness by the windows' reset times or the file's age. A failed write
costs the mirror, never the line.

A hook is removed by dropping its entry from the tracked event, or, for the
event's last entry, by declaring the event as `[]`; deleting the event key
leaves our entries live. `statusLine` has no such handle, since the merge
treats it as an ordinary key that it only adds or overwrites and never
removes. Dropping the key from the tracked file leaves it live on every host,
so removing the status line means editing each live
`~/.claude/settings.json`.

## The settings merge is a one-way mirror

`scripts/claude-settings-merge.sh` asserts the keys this repo declares and
leaves everything else alone, so Claude Code keeps ownership of what it writes
itself (theme, onboarding state, per-project trust). Its header documents the
hook-array semantics. `permissions.allow` and `permissions.deny` are a union
of the tracked rules, the machine-local work fragment
([machine-local-files.md](machine-local-files.md)) and the live file's own, so
a rule removed from the tracked file stays in each live
`~/.claude/settings.json` until you delete it there by hand. The fragment's
`autoMode.environment` list, when it has one, replaces the live list instead.

The cost is that a key set by hand on one machine, or persisted there by the
app when you toggle something, works on that machine and is invisible to
every other one. Nothing reports the difference. `permissions.defaultMode`
was exactly that for months: set on the Macs, absent from this repo, so the
Linux host never got it. The repo's own observations log recorded behaviour
caused by it without anyone noticing it was undeclared. Moving the Claude role
cross-platform did not fix this, because that only propagates keys the repo
already carries.

## The planwright steps catalog is a copy

The review skills reach planwright as steps through a catalog the role
installs at the adopter overlay's `catalogs/steps.yaml`, from
`roles/claude/files/planwright/steps.yaml`. It is a copy, not a symlink:
planwright resolves each overlay file's real path and ignores one that lands
outside the overlay, so a link into this repo is never read.

The copy's first line is a marker comment, and that line is what makes a file
there the role's to replace or remove. While the tracked catalog exists, a
file without it, a symlink, or a `catalogs` that is not a plain directory
fails the run rather than being overwritten; merge its entries into the
tracked catalog, remove it, and re-run. Once the tracked catalog is gone, the
role removes only its own copy and leaves anything else in place. The catalog only declares steps: this repo names them in
`.claude/planwright.yml`, and no adopter-wide list is set, since a step that
sends a diff to an outside service is a per-repository decision.

To retire the catalog, delete the tracked file and run the role once while
`roles/claude/tasks/steps-catalog.yml` still exists, which removes the copy,
then remove the task. Reverting the task alone leaves the copy behind, to
delete by hand.

## Permission layers

| Layer | File | Scope | Persistence |
|---|---|---|---|
| Global tracked | `~/.claude/settings.json` (via this repo) | Cross-project allows + deny list | Durable, committed |
| Global work-only | `~/.config/dotfiles/claude-settings-work.json` | Work-machine permission rules, unioned into the global file, and the auto mode environment list, which replaces the one there | Durable, rendered from 1Password |
| Per-repo tracked | `<repo>/.claude/settings.json` | Project-specific durable allows | Durable, committed |
| Per-repo local | `<repo>/.claude/settings.local.json` | Ephemeral, short rules | Nukeable, gitignored |

A global allow rule naming a path under the home directory opens its pattern
with `$HOME/`, which `scripts/claude-settings-merge.sh` expands per machine,
since Claude Code matches a Bash rule against the literal command. A rule
naming a script inside the planwright plugin cache writes its version
directory as `*`, since a concrete version matches nothing after the next
planwright update; `scripts/claude-planwright-pin-check.sh
roles/claude/files/settings.json` fails on any concrete version. CI runs its
suite; lefthook does not, deliberately. Because `*` also spans spaces and
`/..` segments, each such rule pre-approves any command that merely contains
its script path and verb (`<cache>/<v>/../../../../../../bin/rm ... /scripts/fleet-streamjson.sh
answer x` included), an exposure accepted for these rules. Add a new
plugin-cache rule only with that exposure in mind.

The plugin-cache rules serve the attended mission-control hub, which is
started by hand and so gets none of planwright's `--settings` profiles or
their command guards: `fleet-streamjson.sh pending` and `answer` let it list
and answer a stream-json worker's permission prompts, and
`mc-reclaim.sh reclaim` lets it remove a finished worktree, which the
auto-mode classifier otherwise refuses as destructive. The reclaim
removes only a worktree its own checks clear (no live user, nothing
uncommitted or unpushed, the PR merged or closed; `mc-reclaim.sh --help`
holds the full predicate) and backs its audit files up first. To revert,
drop the rule and run the role.

The hub also drives every tmux pane and posts PR reviews. A global allow
reaches every session, dispatched workers included, so the broad
`tmux send-keys`, `tmux kill-window` and `gh pr review` rules are not global.
Where the hub needs them durably, their layer is this repo's per-repo
`.claude/settings.json`, tracked once it is un-ignored beside
`.claude/planwright.yml` (below), never an untracked local file. The global
`tmux kill-pane -t %<id>` allow is held to one pane by its `ask` twins: a
flag after the pane id (`-a` kills every other pane) or a `;` (tmux's own
command separator) prompts instead.

The global deny list carries only the part of planwright's mission-control
deny floor (its `config/mission-control-settings.json`) that leaves ordinary
work alone: the `git push` forms that delete a remote branch, Read denies on
credential paths, Edit denies on state no session should edit by hand
(planwright's core and decision stores, step and session records, generated
worker settings, and the plugin cache), and the MCP `create_branch` tool. The
Edit denies that open with `//**/` match those paths anywhere on disk and in
every session. That includes dispatched workers, which planwright's own worker
profile exempts from the `.claude/steps/` rule: here a worker records steps
through planwright's scripts only, and the edit tools also refuse planwright's
step-record test fixtures.
The list adds two rules the floor lacks: `Bash(git push * -d)`, since a
trailing `-d` (`git push origin feat -d`) deletes too and the floor's
patterns miss it, and the service account token's Read deny (below, with the
`WebFetch` allow). `mc-posture.sh` refuses
mission control unless every floor entry is in some loaded settings layer,
and it checks the installed release's floor while a running hub keeps the
profile it was launched with, so an entry a planwright update adds fails the
check until the hub relaunches or another layer carries it. Tracking these
lets a playbook run restore them into a rebuilt live file; dropping one
reopens that gap. The rest of the floor (`git checkout`, `switch`, `reset`,
`stash`, `rebase` and the like) stays in planwright's profile on purpose: a
deny here overrides every allow in every session, so it would block ordinary
git everywhere. After a planwright update, copy a new floor entry here only if
it is safe in an interactive session.

The hub relays planwright reports to a session on another host with one exact
`ssh ... planwright-relay '<tmux paste>'` rule, no wildcard, since any extra
word would run on the remote side. `planwright-relay` is an alias from the
1Password-rendered LAN ssh config (`roles/ssh/files/config.lan.tpl`), so the
public rule names no host. The alias exists only after that config renders.
The read-only rules stay global for the same reason the hub rules exist:
planwright's profiles cover only the sessions it launches with `--settings`.

`WebFetch` is allowed globally, the operator's choice for research workers,
which run across the program's repositories, so no per-repo layer covers
them. planwright's worker profile leaves it out because a URL can carry data
out; allow lists union across layers, so this rule fills that gap in every
session, work repositories included, while any layer's `ask` or `deny` for
it still wins. The exposure accepted: a prompt-injected session can read a
file the global read allows (`cat`, `grep`, `jq` and the rest) reach and no
Read deny covers (key files under `~/.config/dotfiles/` such as
`cubic-api-key` among them) and send it out with no prompt. In worker sessions `curl`, `wget` and a `gh api`
call that writes keep their prompt; elsewhere `defaultMode` decides them. To
revert, drop the rule here and delete it from each live
`~/.claude/settings.json` by hand, since the merge keeps live-only rules.

The Read deny on `~/.config/dotfiles/op-service-account-token` narrows that
exposure for the most sensitive file there: it opens every 1Password item the
service account can read. Measured on Claude Code 2.1.353, a Read deny also
refused `head` and `grep` reading the denied path by its literal absolute
path; a glob or a recursive read was not measured, so treat the deny as
narrowing, not closing, the path. Only scripts read the token, run as
processes Claude Code does not inspect, so the deny breaks none of them. Do
not widen it to the other key files without checking their readers:
`/panel-review`'s cubic reviewer reads `cubic-api-key` through a Bash
command a deny could refuse.

Do not add `Bash(sed -n:*)`, `Bash(git log:*)`, `Bash(git diff:*)` or
`Bash(git show:*)` to quiet plain reads. Measured on Claude Code 2.1.353,
their read forms already run unprompted, and such a prefix rule also
approves the forms that write (`sed -n 'w out'`, `git log --output=out`),
which otherwise prompt. A read that still prompts is usually a `cd` outside
the session's working directories followed by a read, or a command using a
shell variable. No general rule fixes either (a folder named in
`permissions.additionalDirectories` covers a `cd` into that folder only), so
write the read with a literal absolute path instead.

The `review-state.sh` and `review-backend-run.sh` rules exist because a review
skill runs these helpers many times a run, and an unattended worker's prompt
can wait hours for an answer. They are per verb, never the whole script:
`evidence run` executes any command it is handed, `evidence record` and
`evidence ci` take the result on the caller's word and `inbox nudge` writes into another session's
socket, so those still prompt. A rule matches only the shape
`roles/claude/files/skills/review-shared/state.md` prescribes (absolute path, nothing chained or
expanded). The `gemini` rule approves an upload, so the script itself refuses
without a recorded consent for `origin`'s repository and takes its
instruction, format, tooling and extra-lens files only from a directory under the temp directory,
with the lens document held to a `discovery-rigor.md` under `~/.claude`. That guard
stops a mistake, not a session set on sending: anything the session can copy
into the temp directory or commit can go, and one that can write the consent
file or repoint `origin` can send from any repository.
`roles/claude/files/scripts/review-backend-run-test.sh`
checks the rules against the verbs that run unprompted and those that must not.

This repo gitignores the contents of every `.claude/` directory rather than
the directory itself, since git never re-includes a file under an excluded
directory, and un-ignores one path: `.claude/planwright.yml`, its tracked
planwright step lists. Tracking another file there means adding its own
negation to `.gitignore`.
