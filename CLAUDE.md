# Dotfiles

Personal dotfiles managed by Ansible: the source of truth for `~/.claude/`,
`~/.config/fish/`, tmux, mise and related surfaces. Edit files here, then run
Ansible to propagate; never edit a materialized file directly. Rationale for
the rules below lives in [docs/](docs/); planned work in `specs/README.md`.

## How Claude config is materialized

Tracked Claude sources live under `roles/claude/files/`, not at runtime paths:

| Runtime path | Tracked source | Mechanism |
|---|---|---|
| `~/.claude/CLAUDE.md` | `roles/claude/files/CLAUDE.md` | Symlink |
| `~/.claude/skills/<name>` | `roles/claude/files/skills/<name>/` | One symlink per tracked directory, `review-shared/` included (`roles/claude/tasks/skills.yml`); other entries are left alone, but one at a tracked name fails the run |
| `~/.claude/scripts/` | `roles/claude/files/scripts/` | Directory symlink (hooks and the status line `settings.json` invokes) |
| `~/.claude/output-styles/` | `roles/claude/files/output-styles/` | Directory symlink, resolved by name from `outputStyle` |
| `~/.claude/settings.json` | `roles/claude/files/settings.json` | jq merge by `scripts/claude-settings-merge.sh`, not a symlink |
| `~/.claude/plugins/data/planwright-planwright/overlay/catalogs/steps.yaml` | `roles/claude/files/planwright/steps.yaml` | Copy (`roles/claude/tasks/steps-catalog.yml`), as planwright ignores a catalog resolving outside the overlay; while the source exists, a file there without the marker first line fails the run |

- Always edit the tracked source; if in doubt, `readlink` a `~/.claude/` file.
- Keep `keep-coding-instructions: true` in
  `roles/claude/files/output-styles/compact.md`: without it the custom style
  replaces Claude Code's built-in coding instructions. A style change needs
  `/clear` or a new session.
- To remove a hook, drop its entry from the tracked event; for its last
  entry, declare the event `[]` (deleting the key leaves our entries live).
  Removing `statusLine` means editing each live `settings.json`.
- Declare any Claude Code behaviour meant to be shared in the tracked
  `settings.json` (including `permissions.defaultMode`), never by toggling it
  in the app: an undeclared key silently differs per machine. Audit by diffing
  a live `~/.claude/settings.json` against the tracked file.

See [docs/claude-config.md](docs/claude-config.md).

## Permissions

Three valid layers, chosen by scope: global tracked
`roles/claude/files/settings.json` for cross-project allows and the deny list
(work-only rules join it from a machine-local fragment); per-repo tracked
`<repo>/.claude/settings.json` for project-specific durable rules; per-repo local `<repo>/.claude/settings.local.json` for ephemeral
rules, kept near-empty. See [docs/claude-config.md](docs/claude-config.md).

## Adding a new Claude skill

1. Create `roles/claude/files/skills/<name>/SKILL.md` with front matter
   (`name`, `description`, and `disable-model-invocation: true` for a
   review skill without a `--nested` mode). Mechanics more than one skill uses
   go in `roles/claude/files/skills/review-shared/`, linked by relative path.
2. A review skill also joins `SKILL_NAMES` and `expected_hint` in
   `roles/claude/files/scripts/skill-contracts.sh`, with a fixture.
3. Declare its word budget (below), commit, and run Ansible from the main
   checkout; links follow the checkout it ran from. Verify in a new session.

Any new tracked directory under `roles/claude/files/` except a skill or
`planwright/` needs a symlink task in `roles/claude/tasks/main.yml`.

## Contract and budget guards

- `roles/claude/files/scripts/skill-contracts.sh` literal-matches
  load-bearing sentences in the review skills and the global `CLAUDE.md`,
  holds the rendered-file templates to their rules, and re-runs when edited. A reword that trips it means the contract moved:
  update the checker and the fixture that plants that drift, in one commit.
- `roles/claude/files/scripts/instruction-budget.sh` holds per-surface word
  budgets. A change that grows or adds a surface re-derives its row there, in
  the same commit. Its suite also holds this file to the line ceiling
  `specs/claude-context` sets and checks that every relative link and
  repo-rooted path here resolves.

## Hooks

- Write the script under `roles/claude/files/scripts/`, `chmod +x` it, and
  reference it from the tracked `settings.json` under `hooks.<Event>` as
  `$HOME/.claude/scripts/<name>.sh`. Only entries invoking that path are
  rebuilt from the tracked file; other tools' entries on the event are kept.
- Keep both `PreToolUse` entries in the tracked `settings.json`: dropping the
  `Read|Edit|Write` one silently unwires `path-guard`, and the `Bash` one runs
  `worker-guard-gate.sh`, user-scope by design and gated on
  `PLANWRIGHT_WORKER_HANDLE`. Do not move it to per-project settings.
- Never wire planwright's hooks (`tool-discovery`, `tasks-pr-sync`, and the
  rest of its `hooks/hooks.json`) in the tracked `settings.json`; the plugin
  wires them and a second entry double-fires.
- `worktree-bootstrap.sh` runs `<repo>/.claude/worktree-bootstrap`
  unsandboxed: inspect it before opening a checkout you did not author. Its
  header documents the marker and how to force a re-run.

See [docs/claude-hooks.md](docs/claude-hooks.md).

## MCP servers

Register any secret-bearing MCP server through a sync script under `scripts/`,
so the secret stays in 1Password: mirror `scripts/claude-mcp-sync-github.sh`,
with a task in both `roles/osx/tasks/homebrew.yml` and
`roles/osx/tasks/upgrade.yml` behind the same `CI` guard. Sign in to `op`
before running them on a non-CI machine. Nothing provisions the Slack MCP
server the review skills DM through; register it by hand where wanted. See
[docs/mcp-servers.md](docs/mcp-servers.md).

## Review backends

The resolver and every prompt-driven backend invocation are stated once, in
`roles/claude/files/skills/review-shared/backends.md`; change them there. An
unresolved host alias must fall back to `work`, matching `scripts/playbook.sh`
(whose `--user-config` refuses instead). The Gemini key sync gives its item's
1Password vault as an explicit `--vault`; the script's item id is that vault's.
Ollama is retired ([docs/ollama.md](docs/ollama.md)), as is the Copilot CLI
backend, so revoke its GitHub OAuth apps ([docs/review-backends.md](docs/review-backends.md)).

## Machine-local files under `~/.config/dotfiles/`

Untracked and optional; absence degrades visibly. Written by hand unless the
row names a writer. Keep machine-specific values here, never in tracked files.

| File | Read by | Holds |
|---|---|---|
| `host` | `scripts/playbook.sh`, `roles/claude/files/skills/review-shared/backends.md` | This machine's inventory alias; empty or whitespace-only counts as absent |
| `ssh-host` | the `sshc` function in `roles/fish/files/fish/config.fish` | `kitten ssh` target hostname |
| `kitty-ssh.conf` | `roles/kitty/files/kitty/ssh.conf` (`globinclude`) | Host-specific kitty `ssh.conf` sections |
| `op-account`, `op-work-item` | `scripts/playbook.sh` | The 1Password account a playbook run's `op` calls use, exported as `OP_ACCOUNT` (set that yourself for a direct script run), where more than one is signed in; `op-work-item` names the account, vault and item of the second item a work-only reviewer renders from, the account and vault a work host's own overlay item is read from, and the item the Claude work settings fragment renders from (0600) |
| `op-service-account-token` | `scripts/op-token.sh`, for the 1Password syncs | Service-account token, a bearer credential (0600) |
| `git-work-email`, `git-work-orgs` | `roles/git/defaults/main.yml` | The work identity written to `~/.gitconfig.work`; `git-work-orgs` names the GitHub owners whose repositories also take it, rendered by `scripts/op-render.sh` from `roles/git/files/git-work-orgs.tpl` |
| `planwright-overlay.supplement.yml`, `planwright-overlay.rendered` | `scripts/op-render.sh` | Mission control's own writes to the planwright adopter overlay, carried over the 1Password item, and the snapshot of the last render that tells them apart (0600), both written by the renderer |
| `pushover-credentials` | `roles/osx/files/health/health-check.sh` | Health-check notification credentials (0600), written by `roles/osx/tasks/health-signal.yml` |
| `health-target` | `roles/osx/files/health/health-check.sh` | The host the health check polls; absent means nothing is polled |
| `work-shell-init` | `roles/fish/files/work-init.fish` | Path of a second config manager's shell init to source |
| `slack-users.json` | `roles/claude/files/skills/review-shared/slack.md` | GitHub login to Slack user ID (0600), written by the skills |
| `cubic-api-key` | `roles/claude/files/skills/panel-review/reviewer-backend.md`, through the cubic entry's `cli.env_files` | The cubic.dev CLI's API key (0600), written by `scripts/op-key-sync.sh` from the `dotfiles-cubic-api-key` item, without which a playbook run where `op` works fails |
| `code-review-egress.json` | `roles/claude/files/skills/review-shared/egress.md` | Per-repo (and per-reviewer) upload consents (0600), written by the skills |
| `bot-review.json` | the `/bot-review` skill, `/panel-review`'s `reviewer:<name>` backend, `/peer-review` (its login patterns) | Named third-party reviewers, one schema (0600), rendered by `scripts/op-render.sh` from `roles/claude/files/skills/bot-review/bot-review.json.tpl` |
| `claude-settings-work.json` | `scripts/claude-settings-merge.sh` | Work-only permission rules unioned into `~/.claude/settings.json`, and the `autoMode.environment` list that replaces the one there (0600), rendered by `scripts/op-render.sh` from `roles/claude/files/claude-settings-work.json.tpl` and the item `op-work-item` names |
| `sibling-repos.json` | `roles/claude/files/skills/review-shared/siblings.md`, for `/code-review` and `/panel-review` | Consuming repository to its producers' clone paths (0600), rendered by `scripts/op-render.sh` from `roles/claude/files/skills/review-shared/sibling-repos.json.tpl` |
| `private-identifiers` | `scripts/gitleaks-identifier-rules.sh`, `roles/claude/files/scripts/identifier-check.sh` | Names that must never reach a committed file |
| `claude-instructions-inventory/` | the `specs/claude-instructions` tasks, by hand | Dated instruction-surface audit (directory 0700, files 0600) |
| `review/` | `roles/claude/files/scripts/review-state.sh`, through `roles/claude/files/skills/review-shared/state.md` | Lock root for the review skills: writer locks, session registry, inboxes, and `/bot-review`'s per-PR decision ledgers, never pruned (directory 0700, created by the helper) |

Service-account items live in the `Dotfiles Service Account` vault (service
accounts cannot read Personal or Private); moving one there reassigns its id.
[docs/machine-local-files.md](docs/machine-local-files.md) has the rest.

## Identifier check

Do not wire `scripts/gitleaks-identifier-rules.sh` into a hook or CI without
first amending `specs/dev-services`, which retired that guard. The review-time
check is `roles/claude/files/scripts/identifier-check.sh`, run by hand at task
review; it never blocks a commit. See [docs/identifier-guard.md](docs/identifier-guard.md).

## Ansible role layout

`main.yml` runs one platform baseline per host by `os_family` guard
(`roles/osx/` on Darwin, `roles/linux/` on Debian); every other role runs
everywhere, tagged `user-config` for the sudo-free `playbook.sh --user-config`.
A task escalating in one runs only to repair drift or is tagged `privileged`.
Claude config belongs only in `roles/claude/`.

`roles/services/` runs everywhere but guards itself: on Debian it provisions
the services declared in `roles/services/defaults/main.yml`, on Darwin only
the older `~/.my.cnf` and colima content. Add a dev service as an entry there,
not a task edit; one needing more names its own file in a `setup:` field.

- Never make `~/.my.cnf` or `~/.npmrc` a symlink into this repo: their
  content is credentials, so the roles insert a marked `blockinfile` block.
- Never commit a real hostname or LAN IP. A host declares itself through
  `DOTFILES_HOST` or the `host` file; `scripts/playbook.sh` refuses any value
  that is not a single host listed in `hosts`.

See [docs/ansible-roles.md](docs/ansible-roles.md).

## Git, fish and the editor

- Never symlink `~/.gitconfig` at the tracked config: `git config --global`
  writes through a symlink into this public repo. The role keeps one marked
  include block at the top of a real file; leave it at the top, since later
  keys win. Declaring a multi-valued key such as `credential.helper` adds a
  value rather than overriding one. When the role reports a foreign symlink,
  add the include there by hand. See [docs/gitconfig.md](docs/gitconfig.md).
- In `roles/fish/files/work-init.fish`, keep `GIT_DUET_GLOBAL false` after the
  source and outside the guard; keep `config.fish` skipping `mise activate`
  when the shims are already on `PATH`, and its login block appending, not
  prepending, runtime bins. See
  [docs/work-shell-init.md](docs/work-shell-init.md).
- Name the editor `vi`, keep `vim-tiny` in `linux_apt_packages`, and never
  delete the `nv` alias: the `tm.fish` workspace functions type it. See
  [docs/editor.md](docs/editor.md).
- On a headless host, `git push` needs an SSH remote, not `https://`, and the
  generated key registered as an Authentication key; `gh` needs
  `gh auth login --insecure-storage` once. Do not export `GH_TOKEN` from a
  file, fetch it from 1Password at shell start, or use a GitHub App; a host
  spanning owners needs a classic-scoped token. See
  [docs/github-auth-headless.md](docs/github-auth-headless.md).

## planwright from the shell

`roles/fish/files/planwright.fish` exports `PLANWRIGHT_ADOPTER_OVERLAY` and
`PLANWRIGHT_FLEET_STATE_DIR` for every shell, keeping a non-empty value
already set. `tower` launches `/planwright:tower` under planwright's tower
permission profile, fails closed without a live install, the profile, `jq`
or a non-empty `permissions.deny`, and refuses flags that would replace or
disable it. Never merge that profile into the tracked `settings.json`. The
rationale is in `roles/fish/files/fish/functions/tower.fish`, and
`scripts/fish-tower-test.sh` pins it.
