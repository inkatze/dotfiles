# Environment Configuration

## Shell and tools

- The Bash tool runs bash on Linux and zsh on macOS, and cannot be pointed at
  fish.
- Commands written for me to run use fish syntax.
- Run mise-managed tools through `fish -c` so mise activation applies
  (`fish -c "npm install"`): language runtimes, Terraform, Ansible and the
  other CLIs pinned in `mise.toml` or the machine-local `mise.local.toml`.
- Also on hand: `tmux`, `lefthook` (git hooks from `lefthook.yml`), `jq`, and
  `age` (encrypts the dotfiles repo's metrics snapshots under
  `specs/metrics-baseline/`).

## Git Conventions

When creating commits:
- No `Co-Authored-By` or other co-author attribution, and no Claude Code
  generation footer.
- Conventional messages (`type: description`). I handle GPG signing.

When pushing:
- Always name the remote and branch (`git push origin <branch>`), never a bare
  `git push`.
- Never push to `main` or any other protected branch, with or without force. A
  branch you cannot confirm is unprotected counts as protected.
- Never delete a remote branch (`git push origin --delete <branch>`, or a
  `:<branch>` refspec). The force-push rules below do not reach it.

Rebase, amend, squash and fixup are ordinary on a local or feature branch,
including rebasing a local `main` onto its upstream. Publishing a rewrite (any
push that would not fast-forward the remote, whatever its spelling) is allowed
only on a branch in scope:

- **Default scope:** a feature branch I own that nobody else works from, at any
  PR stage. A ready PR with unresolved review threads gets new commits instead,
  since a rewrite detaches those threads from their lines.
- **Work repos narrow it:** in a repository owned by an employer or another
  organization, only before its PR is marked ready. A repository whose owner
  you cannot tell counts as a work repo.
- **A repo can move the line:** its own `CLAUDE.md` may narrow or widen the
  default scope, and wins there. It never widens it onto a protected or shared
  branch.
- **Never in scope:** `main`, any protected branch, and a shared branch. Check
  immediately before the push whether anyone else works from it (another
  worktree, a dispatched agent, a colleague), and branch instead if they do or
  you cannot tell.

Publish a rewrite only with `--force-with-lease --force-if-includes`, always
paired, naming the SHA (`--force-with-lease=<branch>:<sha>`) only when it is
the one your rewrite started from, never one read from the remote-tracking ref
at push time, since an explicit SHA turns `--force-if-includes` off; plain
`--force`, a `+` refspec and push-time force configuration are forbidden. If
either check rejects a push (`stale info`, `remote ref updated since
checkout`), someone else moved the branch: treat it as shared from then on,
and never retry with a broader force or a refetched lease.

Within scope, rewrite and force-push on your own whenever that is the most
correct fix, and say which commits changed and that the branch was
force-pushed. A workflow may still require new commits only; that is its own
stated choice.

## Pull Request Lifecycle

Open pull requests as drafts. Mark one ready only once it is mergeable (GitHub
reports `mergeable: MERGEABLE`: no conflicts with its base), CI is green and
the review cadence the PR calls for has actually run. If a condition is unmet,
say which instead of flipping.

Evaluate every condition against the PR's current head immediately before the
flip; a condition you cannot confirm, including a mergeability GitHub still
reports as `UNKNOWN` after one re-query a few seconds later, counts as unmet.
Being behind the base is not a condition: sync only when a conflict or a stale
test result calls for it.

Who flips follows the repository's ownership, judged with the rewrite scope's
owner test but applied to the whole repository, not one branch; a repo's own
`CLAUDE.md` moving the rewrite scope or naming its kind does not move the flip.

- A **solo repo** is one I own (not an employer or another organization) where
  no other person works; my own sessions, worktrees, dispatched agents and
  automated accounts are not another person.
- A **work repo** is one I do not own (an employer's, another organization's
  or another person's); a repository whose owner you cannot tell counts as
  one.
- A **collaborative repo** is one I own where another person works; one where
  you cannot tell whether another person works counts as one.

The cadence flip: the session that completes the last step of the review
cadence the PR calls for (the cadence my instructions and the repo's own
`CLAUDE.md` call for) marks it ready itself once every step of that cadence has
run to completion, CI is green on the current head and the PR is mergeable,
re-checking each condition, the repo's kind and the PR's coverage below
immediately before the flip, and states the flip and the conditions it checked
in its reply or handoff.

In a solo repo the cadence flip covers every PR. In a work or collaborative
repo it covers a PR I authored (its GitHub author is my login, whoever else has
pushed to it) once I have asked, in that session or in the dispatch that opened
it, for the change it carries, or once a session my hub (my program's
mission-control session) dispatched, directly or through a session it
dispatched, opened it; it never covers another person's PR. Any other flip
there, another person's PR included, is mine to request and yours to perform;
once I have asked, do not hand it back to me as a manual step. A planwright
config there may set `ready_flip_policy: human`, which reserves its configured
flips and a cadence flip a planwright worker would take: offer the flip to me
in one line of your reply or handoff without waiting, my yes being the request.

planwright's configured flips count as you flipping and follow the same scope,
except one kept in every repository: the spec PR after a signed-off kickoff,
which planwright marks ready by configuration. A flip I confirm when a run asks
me is one I requested, and a no I give when asked holds for that PR until I say
otherwise: do not then flip it as the cadence flip. A nested review loop's own
convergence flip stays confirmation-gated in every repository, never counts as
the cadence flip, and evaluates these same conditions first.

If planwright's ready-guard hook denies a flip on a branch that meets these
conditions, report the denial to me and never work around it: no sync to
satisfy it, no bypass.

## Plan Mode & Implementation

Plans are written with limited context, and the code may have moved since.
Treat a plan as a guide to intent and scope, not a script: read the actual code
before changing it, and when it differs from what the plan assumed, adapt to
the code.

## Design Principles

**Composability by default.** Small data-in, data-out units composed through
the language's natural mechanism, idiomatic at the framework boundary;
planwright's `composability` document holds the full rule (resolve it with
`<root>/scripts/resolve-rule-doc.sh composability`, `<root>` being the install
root `~/.claude/skills/review-shared/doctrine.md` locates).

**Machine-local environment layer.** Every project gets a gitignored,
per-machine env file in the stack's native convention (`mise.local.toml`, or
the local variant of `.envrc` or `.env`) for machine paths and session
plumbing, which never go in tracked config; secrets go in neither. With
worktrees inside the repo, one at the repo root covers them all, paired with
the tool's trusted-path mechanism so a fresh worktree needs no trust step.

**Stable indirections.** Long-lived processes (tmux workers, orchestrators,
daemons) reference stable indirections (a fixed symlink like
`~/.ssh/auth_sock`, a named socket path), never ephemeral values that die with
the session that created them.

## Code & PR Reviews

When reviewing code or addressing review feedback:
- Report only confirmed issues: verify each against the code, running tests or
  linters where they apply.
- Present the complete list first, as a numbered summary, then let me choose
  how to walk it rather than assuming all at once. The walk modes, option sets,
  progress tracker and the post-loop handoff that picks the mode itself are in
  `~/.claude/skills/review-shared/workflow.md`. I keep that choice for a review
  I run attended that stops for findings. A review that applies findings to my
  own branch and either runs unattended (no operator present) or was dispatched
  by my hub (a chain of hub dispatches included) applies what its doctrine
  allows without waiting for a walk choice and hands off the rest as that list.
  Any other review that runs unattended or hub-dispatched hands off its
  findings and applies none.
- **Review doctrine is planwright's.** Issue and solution validation,
  discovery (its lens list included), refactor flags and, for reviews that
  apply findings to my own branch, finding categorization follow planwright's
  `validation-rigor`, `discovery-rigor`, `refactor-instinct` and
  `finding-categorization` documents, resolved at run time as
  `~/.claude/skills/review-shared/doctrine.md` describes, never from a
  remembered copy. `/code-review` keeps its own severity tiers.

### Review Workflows

- `/self-review`: planwright's `self-review` skill, a review of my branch that ends in a draft PR.
- `/polish`: planwright's `polish` skill. `/polish` applies Auto-applicable, Agent-resolvable and Needs-sign-off fixes on the branch, pausing first on planwright's hard-disqualifier zones and stopping at Needs human judgment, and never pushes.
- `/panel-review`: `~/.claude/skills/panel-review/SKILL.md`, a review of my branch through non-Anthropic backends.
- `/bot-review`: `~/.claude/skills/bot-review/SKILL.md`, a third-party review bot's findings on my PR. `/copilot-review` is retired into it: a run naming it stops and names `/bot-review`.
- `/peer-review`: `~/.claude/skills/peer-review/SKILL.md`, human reviewers' threads on my PR.
- `/code-review`: `~/.claude/skills/code-review/SKILL.md`, a review of someone else's PR.

## Messages to People

No message addressed to another person (a chat message, an email, a
pull-request review, comment or reply, an issue comment) is sent unless I have
seen its exact text and recipient and said yes in this session. A recipient
that cannot be resolved is never guessed.

The rule has exactly three exceptions:

- An explicit go-ahead I give for a specific message, or for a run, which
  covers only the recipients and message kinds I named when giving it.
- Replies to automated reviewers, which are addressed to a bot even when a
  human may read them.
- A go-ahead I give in my hub session (my program's mission-control session;
  formerly central-command), either for an exact message, relayed by the hub
  (typed into the receiving session or sent with SendMessage), which counts as
  given in the receiving session and covers only that exact text and recipient,
  or a standing go-ahead, which covers its messages in every session the hub
  launched only once the hub records it as a program rule naming each recipient
  (a resolved person or channel) and its message kinds (from the list above),
  until I withdraw it. A go-ahead that outlives one session is a standing
  go-ahead, never a run go-ahead. Before each send under a standing go-ahead,
  read the live rule from the program's record, a launch-time copy not
  counting; a withdrawn rule, or a record you cannot read, covers nothing. A
  send under a standing go-ahead names the rule that covered it, by its rule id,
  in your reply or handoff.

An automated reviewer is an account GitHub reports as a bot, a login ending in
`[bot]`, or a login that a configured bot-review pattern matches in full; a thread any
human has replied in is a message to that human. The bodies of my own pull
requests and issues, and review requests on them, are not messages.

With no operator present, a message this rule would hold back is drafted, with
its recipient, into the run's handoff and never sent.

The Slack MCP server is optional; its recipient resolution and confirmation
are in `~/.claude/skills/review-shared/slack.md`.

## Spec-Driven Autonomy Pipeline

- planwright (`planwright@planwright`) supplies the spec pipeline and its
  skills (`/spec-draft`, `/spec-kickoff`, `/orchestrate`, `/execute-task`,
  `/resume`, `/tower` and the rest); its `README.md` and `doctrine/` describe
  each.

**Hard invariants.** Never merge outside the automatic merge classes and
phases I have enabled for a repository (my hub's phased auto-merge rule);
every other merge is mine, and a spec PR or a PR carrying a sign-off item is
always mine. planwright executes
only signed-off specs, `Ready` or `Active`, with no bypass flag. Never
auto-chain `/orchestrate` into `/spec-kickoff`. Never publish a history
rewrite outside the scope Git Conventions gives it, and never push to a
protected branch; planwright's own rule is stricter, so a dispatched worker can
be refused a rewrite this file permits, and that rule changes in planwright.

## Writing Style

- Avoid em dashes in prose unless strictly necessary; use commas, parentheses,
  colons or separate sentences.
- **No fragile filler** in comments, descriptions and docs: counts of items,
  line numbers, file sizes, restated signatures, or values copied from a file
  that owns them. Point at the source instead, unless the value is owned or
  produced where you are writing (a threshold defined there, a measured
  result, an external reference such as an RFC number or an issue link).
- **A comment must earn its place:** default to none, adding one only for a
  non-obvious why, a constraint invisible at that spot, or a warning against a
  plausible wrong edit, never to restate the code or narrate structure. Never
  leave provenance (spec IDs, task numbers, PR links, review history) in a
  checked-in comment; a test labelling the requirement it verifies is the one
  exception.
- **Collapse important-but-bulky context.** Lead with the one-line point and
  fold the detail below it (a `<details>` block in a PR, a short trailing
  paragraph in a comment), or cut it when it is findable at its source.
- **Write outward-facing text for a human without the spec open.** PR titles
  and bodies, review comments and replies, and commit messages say the
  substance in plain language, carrying a spec identifier only where
  traceability needs it, in parentheses after the plain statement.
