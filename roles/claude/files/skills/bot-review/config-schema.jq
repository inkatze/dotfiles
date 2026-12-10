# The review config's schema rule, for both of its checks: scripts/op-render.sh
# runs review_config_errors over the rendered file before it lands (after its
# own version check, which every rendered JSON file shares), and
# skill-contracts.sh runs review_template_errors over the committed template.
# Each emits one message per violation; none means valid. reviewer_for_repo is
# not a check: /bot-review reads an entry through it at run time.

def required_hosted:
  ["login_pattern", "rerequest", "reviewed_head_regex", "build_id_regex",
   "draft_policy", "opt_out_label"];
def optional_hosted:
  ["body_marker_regex", "finding_key_regex", "addressed_marker_format", "reviewed_head_check",
   "draft_setting", "opt_in_label", "auto_opt_in", "gating_checks",
   "requirement_level_hint", "repo_config_path", "reply_suffix",
   "feedback_reaction", "errored_review_regex", "quota_refusal_regex",
   "request_notes", "repos"];
# Fields a template references with ` | json`, so they land typed.
def json_hosted: ["gating_checks", "auto_opt_in", "repos"];
# What an entry's `repos` override may replace for one repository: how a review
# is asked for there. Who the bot is and how its comments read stay the
# entry's own, since /peer-review and surfaces.jq read those unmerged.
def repo_override_fields:
  ["rerequest", "opt_in_label", "auto_opt_in", "draft_policy", "draft_setting",
   "requirement_level_hint", "request_notes"];
def rerequest_fields: ["method", "login", "command", "incremental_command"];
def rerequest_methods: ["request", "comment", "push", "label"];
def draft_policies: ["reviews-drafts", "skips-drafts"];
# The template reference syntax, for scripts/op-render.sh too: `w` captures
# the work source's prefix (null for the default item), `f` the item field,
# `j` the suffix that parses its value as JSON. Text templates take the
# default item only.
def op_reference_inline:
  "\\{\\{ op://__OP_VAULT__/__OP_ITEM__/(?<f>[A-Za-z0-9_.-]+) \\}\\}";
def op_reference:
  "^\\{\\{ op://(?:__OP_VAULT__/__OP_ITEM__|(?<w>__OP_WORK_VAULT__/__OP_WORK_ITEM__))/(?<f>[A-Za-z0-9_.-]+)(?<j> \\| json)? \\}\\}$";

def _one_of($p; $allowed):
  if (. as $v | $allowed | index([$v])) then empty
  else "\($p): must be one of \($allowed | join(", ")), got \(tojson)" end;

def _rendered_value_errors($p):
  . as $e
  | ( (keys - ["rerequest", "cli"] - json_hosted)[] as $k
      | select(($e[$k] | type) != "string")
      | "\($p).\($k): not a string" ),
    ( (keys[] | select(test("_regex$|^login_pattern$"))) as $k
      | select(($e[$k] | type) == "string")
      | try ("" | test($e[$k]) | empty) catch "\($p).\($k): does not compile as a regex" ),
    ( .rerequest
      | if type != "object" then "\($p).rerequest: not an object"
        else
          ( (keys - rerequest_fields)[]
            | "\($p).rerequest: unknown field \(.)" ),
          ( to_entries[] | select(.value | type != "string")
            | "\($p).rerequest.\(.key): not a string" ),
          ( if has("method") | not then "\($p).rerequest: missing required field method"
            else
              (.method | _one_of("\($p).rerequest.method"; rerequest_methods)),
              ( if .method == "request" and ((.login // "") == "")
                then "\($p).rerequest: method request needs login" else empty end ),
              ( if .method == "comment" and ((.command // "") == "")
                then "\($p).rerequest: method comment needs command" else empty end ),
              ( if .method == "label" and ((($e.opt_in_label) // "") == "")
                then "\($p).rerequest: method label needs opt_in_label" else empty end ),
              ( if has("incremental_command") and .method != "comment"
                then "\($p).rerequest: incremental_command applies only to method comment"
                else empty end )
            end )
        end ),
    ( .draft_policy | select(type == "string") | _one_of("\($p).draft_policy"; draft_policies) ),
    ( if .draft_policy == "skips-drafts" and ((.draft_setting // "") == "")
      then "\($p): draft_policy skips-drafts needs draft_setting naming the repository-side setting"
      else empty end ),
    ( if (.reviewed_head_regex // "") != "" and (.reviewed_head_check // "") != ""
      then "\($p): set reviewed_head_regex or reviewed_head_check, not both" else empty end ),
    ( if has("reviewed_head_check") and (.reviewed_head_check | type) == "string"
        and (.reviewed_head_check | test("^\\s|\\s$"))
      then "\($p).reviewed_head_check: leading or trailing whitespace" else empty end ),
    ( if has("finding_key_regex") and (has("addressed_marker_format") | not)
      then "\($p): finding_key_regex needs addressed_marker_format" else empty end ),
    ( if has("auto_opt_in") and (.auto_opt_in | type) != "boolean"
      then "\($p).auto_opt_in: must be true or false" else empty end ),
    ( if (.auto_opt_in == true) and ((.opt_in_label // "") == "")
      then "\($p): auto_opt_in needs opt_in_label" else empty end ),
    ( .addressed_marker_format | select(type == "string")
      | if contains("{key}") then empty
        else "\($p).addressed_marker_format: must contain {key}" end ),
    ( if has("gating_checks")
        and ((.gating_checks | type) != "array"
             or (.gating_checks | map(type == "string" and . != "") | all | not))
      then "\($p).gating_checks: must be an array of non-empty strings" else empty end );

# Whether a string can name a GitHub repository as <owner>/<repo>. \z, not $:
# jq's $ also matches before a trailing newline, which would admit a name no
# repository has. The owner takes `_`: a managed user's login ends in
# `_<shortcode>`.
def _is_repo:
  type == "string" and test("\\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\\z")
  and (split("/")[1] | IN(".", "..") | not);

# The one merge rule, shared by the check and the run-time read so the
# renderer never approves an entry the skill would read differently.
def _with_override($o): del(.repos) + $o;

# Whether an error message, path prefix stripped, sits at field $k. A
# cross-field message (": auto_opt_in needs opt_in_label") sits at none, so it
# stays excused even when an override changes a field it names: today every
# such change either clears that message or raises a new one.
def _names_field($k): startswith(".\($k):") or startswith(".\($k).");

# Each override is checked as the entry it produces, so a method one
# repository takes still finds the fields it needs.
def _repos_errors($p):
  . as $e
  | if has("repos") | not then empty
    elif (.repos | type) != "object" then "\($p).repos: not an object"
    else
      # Only what an override breaks: an entry's own error is reported against
      # the entry, and against an override only when it changes that field.
      ([$e | _with_override({}) | _rendered_value_errors("")]) as $own
      | ( .repos | keys | group_by(ascii_downcase)[] | select(length > 1)
          | "\($p).repos: \(map(tojson) | join(" and ")) name one repository" ),
        ( .repos | to_entries[] | "\($p).repos.\(.key)" as $rp | .value as $o
          | if (.key | _is_repo | not)
            then "\($p).repos: \(.key | tojson) is no <owner>/<repo> key"
            elif ($o | type) != "object" or ($o | length) == 0
            then "\($rp): must be an object naming the fields it replaces"
            else
              ($o | keys - repo_override_fields) as $foreign
              # An empty plain reference renders as no field, so an empty
              # value can only arrive inside the JSON-typed map, a nested
              # rerequest field included. An unknown rerequest field is left to
              # the merged check, which names it unknown rather than empty.
              | ( [$o | del(.[$foreign[]]) | to_entries[] | select(.value == "" or .value == null) | .key]
                  + [$o.rerequest | objects | to_entries[]
                     | select((.key | IN(rerequest_fields[])) and (.value == "" or .value == null))
                     | "rerequest.\(.key)"]
                ) as $cleared
              | ($foreign[] | "\($rp): cannot replace \(.)"),
                ($cleared[] | "\($rp).\(.): empty; an override replaces a field, it cannot clear one"),
                # The rest is checked without any field those already refused
                # (a rerequest whole, for an empty field of its own), so none
                # of it is reported twice.
                ( ($foreign + [$cleared[] | split(".")[0]]) as $refused
                  | ($o | del(.[$refused[]])) as $kept
                  | [$kept | to_entries[] | select(.value != $e[.key]) | .key] as $changed
                  # An entry's own error is excused only when it names no field
                  # the override changes: matching message text alone would
                  # excuse a swap between two invalid values whose message
                  # omits the value.
                  | [$own[] | select(. as $m | $changed | any(. as $k | $m | _names_field($k)) | not)] as $excused
                  | ([$e | _with_override($kept) | _rendered_value_errors("")] - $excused)[]
                  | "\($rp)\(.)" )
            end )
    end;

def _template_value_errors($p):
  ( if (.rerequest | type) == "object" and (.rerequest | has("method"))
    then empty else "\($p).rerequest: needs a method reference" end ),
  ( del(.cli) | paths(scalars) as $path | getpath($path) as $v
    | "\($p).\($path | map(tostring) | join("."))" as $at
    | if ($v | type) != "string" or ($v | test(op_reference) | not)
      then "\($at): not an op:// reference"
      elif (json_hosted | index([$path[0]]) != null) != ($v | capture(op_reference).j != null)
      then "\($at): takes a \(if json_hosted | index([$path[0]]) then "| json" else "plain" end) reference"
      else empty end ),
  ( [del(.cli) | paths(scalars) as $path | getpath($path) | strings
     | select(test(op_reference)) | capture(op_reference).w != null] | unique
    | if length > 1 then "\($p): references both the default item and the work item" else empty end );

def _entry_errors($name; $mode):
  "reviewers.\($name)" as $p
  | if type != "object" then "\($p): not an object"
    else
      . as $e
      | ( (keys - required_hosted - optional_hosted - ["cli"])[]
          | "\($p): unknown field \(.)" ),
        ( if (keys - ["cli"] | length) == 0 then
            (if has("cli") then empty
             else "\($p): carries neither hosted mechanics nor a cli block" end)
          else
            ( required_hosted[] as $k
              | select(($e[$k] // "") == "")
              | select($k != "reviewed_head_regex" or (($e.reviewed_head_check // "") == ""))
              | "\($p): missing required field \($k)" ),
            ( if $mode == "rendered" then _rendered_value_errors($p), _repos_errors($p)
              else _template_value_errors($p) end )
          end ),
        ( if has("cli") and (.cli | type) != "object"
          then "\($p).cli: not an object" else empty end )
    end;

def _config_errors($mode):
  if type != "object" then "config: not a JSON object"
  else
    ( (keys - ["version", "default", "reviewers"])[]
      | "config: unknown top-level field \(.)" ),
    ( if (.reviewers | type) != "object" or (.reviewers | length) == 0
      then "config: reviewers must be a non-empty object"
      else .reviewers | to_entries[] | .key as $n | .value | _entry_errors($n; $mode)
      end ),
    ( if (.default | type) != "string" or .default == ""
      then "config: missing required field default"
      elif (.reviewers | type) == "object" and (.default as $d | .reviewers | has($d) | not)
      then "config: default names \(.default), which is not under reviewers"
      else empty end )
  end;

def review_config_errors: _config_errors("rendered");

def review_template_errors:
  ( if .version == 1 then empty else "template: version must be 1" end ),
  _config_errors("template"),
  ( if .default == "cubic" then empty else "template: default must name the cubic entry" end ),
  ( if (.reviewers | type) == "object" and (.reviewers | has("copilot")) then empty
    else "template: no copilot entry" end );

# The entry a PR in $repo (<owner>/<repo>) is read with: the named entry, each
# field its override for that repository names replaced whole.
# A $repo no override key could name (empty, a URL, an unfilled placeholder)
# is refused, never read as a repository with no override. So is a `repos`
# that is no object, has a key naming no repository or two keys naming the
# same one, or holds an override that is empty, no object or introduces an
# error, whichever repository it names, since the file may never have passed
# the renderer. Errors in the entry's own field values, and an override
# keeping such a value unchanged, are left to the renderer.
def reviewer_for_repo($name; $repo):
  if ($repo | _is_repo | not)
  then error("\($repo | tojson) is no <owner>/<repo>")
  elif (.reviewers | type) != "object" or (.reviewers | has($name) | not)
  then error("no reviewer named \($name)")
  elif (.reviewers[$name] | type) != "object"
  then error("\($name): not an object")
  else .reviewers[$name]
    | [_repos_errors($name)] as $refused
    | if ($refused | length) > 0 then error($refused | join("; "))
      else
        # The check above refuses two keys naming one repository, so at most
        # one matches.
        [(.repos // {}) | to_entries[]
         | select((.key | ascii_downcase) == ($repo | ascii_downcase)) | .value] as $matched
        | _with_override($matched[0] // {})
      end
  end;
