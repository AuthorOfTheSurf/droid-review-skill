---
name: maintain-droid-review-skill
description: Maintainer pass over the droid-review, droid-feedback and droid-history skills — check them against the installed droid CLI (model catalog, effort levels, flags, the stream-json events the script parses), move the model shortcuts the user picks, run the script's paths against a stub droid, and keep README / SKILL.md / the script in agreement. Run only when the user asks to maintain, check, or update the droid skills or their shortcuts, or after a droid upgrade.
---

# Maintain the droid-review skill

`skills/droid-review/droid-review.sh` wraps a CLI this repo does not control,
and most of what it depends on breaks **silently**: droid ships a model and
`opus` keeps pointing at the old one because the old id still validates; a
help format changes and effort checks quietly switch off; a flag is renamed and
droid ignores the unknown one. This pass finds that drift, proves the script
still works, and ships the corrections.

Two kinds of change come out of it. **Contract breakage** (the script no longer
reads droid correctly) is a bug: fix it, show the evidence. **Which models earn
a shortcut** is the user's judgment, not yours: gather the evidence, recommend,
change only what they pick.

## 0. droid must be logged in — stop if it is not

Before anything else, in about two seconds:

```bash
droid doctor --checks auth 2>&1 | grep -q '✓ Auth verification' && echo "logged in" || echo "NOT LOGGED IN"
```

On `NOT LOGGED IN`, **stop the pass here**: run no other step, and tell the user
to log in (start `droid`, then `/login`) and ask again. This is a hard blocker,
not a check to work around or come back to. Logged out, droid still answers
`--help` and `--list-tools`, but with a shorter model list and no warning, so
`--whats-new` and `--efforts` look healthy and are wrong, and `record-models.py`
would record a model under a later droid version than the one it came with (a pass once reported
`gpt-6.2-sol` as "droid does not take it yet" for this reason), and every real
run fails with "Authentication failed". Everything found that way has to be
redone. If the line reads `NOT LOGGED IN` while `droid doctor --checks auth`
shows the user is logged in, droid renamed the check: fix the grep here.

## 1. Get current

```bash
git pull
droid --version            # compare with "as of droid X" above shortcut()
skills/droid-review/droid-review.sh --whats-new
```

**Echo the `--whats-new` output into your reply verbatim, every run**, before
anything else. It is what the user sees at the top of droid's `/model` picker
(new models, discounts, deprecations), the models each droid version added,
and each shortcut checked against the other versions of its model, and they
decide from it. Having it in the transcript is the point.

Its ADDED section opens with `droid X, not recorded yet` when this droid lists
models `skills/droid-review/models-since.txt` does not have: those are what is
new since the last pass. Echo the output first, then record them, and commit
the file with the pass:

```bash
.claude/skills/maintain-droid-review-skill/record-models.py
```

`models-since.txt` is the skill's own record of the droid version each model
was first seen on (`--efforts` shows it as `since`), which is how users tell a
new model, or a new version of one, from the rest. A line is added once and
never changed: the version is that of the pass that first saw the model, so
run the pass on each droid upgrade to keep the versions close to droid's own.

If droid itself is behind, everything below is too; say so, and let the user
decide whether to update droid first.

**Are Claude Code mods on for this account?** Running reviews show in a band
above the prompt (README: "Live status in Claude Code"), which a mod draws
(`skills/droid-reviews`), and mods are rolling out remotely. Check
from an empty directory, in one line of the report:

```bash
(cd "$(mktemp -d)" && claude plugin test 2>&1 | tail -1)
```

`no hooks module to load` means mods can load, and the band with them.
`turned off in this process` means not yet; `turned off here` means a
setting blocks them. Either way the reviews run as before, without the band.

## 2. Contracts — does the script still read droid?

Each check is cheap and needs no model run unless it says so.

**Model catalog and efforts.** `catalog()` reads droid's own model list,
`droid.list_models` asked over JSON-RPC (`skills/droid-review/registry.py`) —
what the interactive `/model` picker shows — and for a model that leaves out,
the `Model details:` in `droid exec --help`. The list takes two seconds, so the
answer is kept for an hour in the temp folder, per droid binary. The listings
(`--efforts`, `--whats-new`) ask for it afresh; only when droid gives no list
do they fall back to the ids `droid exec -m x --list-tools` prints (stderr),
which takes ten seconds or more. A run reads `catalog local`, the help plus
the kept list: before its files are written when it has something to check
(an effort, or a model that is not a shortcut), and otherwise after, for the
model's default effort. An id those two do not list is put to droid afresh
before the script says "no such model". A named effort that cannot be checked
(no model list, or a model listed without levels) stops the run with exit 2,
because droid runs an effort a model does not take without a word;
`DROID_REVIEW_UNCHECKED_EFFORT=1` lets it through. A run with no effort named passes droid the
model's default as `-r`: left unsaid, droid uses the level in the user's own
settings (`sessionDefaultSettings.reasoningEffort`) for every model. The run
still records no effort.

```bash
d=skills/droid-review/droid-review.sh
$d --efforts                      # every accepted id: default, supported levels, shortcut
$d --efforts | awk '/\(droid gives none\)/ && $1 !~ /^custom:/'   # must print nothing
```

Every built-in id must show levels. A built-in id with `(droid gives none)` means
droid's model list stopped answering or changed shape: fix `models()` and
`levels()` in `registry.py`. Ask droid by hand to see what it says now:

```bash
printf '%s\n' '{"jsonrpc":"2.0","factoryApiVersion":"1.0.0","type":"request","id":"1","method":"droid.list_models","params":{"includeDisabled":true}}' \
  | droid exec --input-format stream-jsonrpc -o stream-jsonrpc | head -c 1500
```

Until droid 1.36 this was read out of the droid binary, whose bundle was
readable JavaScript; 1.36 compiled it, and every model the help leaves out lost
its levels at once, so effort checks went quiet and a `"gemini max"` meant to
exit 2 started a review. To confirm the list is still trustworthy, check it
against the help wherever both list a model — they must agree exactly:

```bash
droid exec --help | sed -n '/Model details:/,/^$/p' | grep ' - '   # eyeball against $d --efforts
```

`--whats-new` reads more of the same list: `isNew` (the badge), `promoLabel`
(`tokenMultiplier` is the price with the promotion already taken off),
`deprecated` with `deprecationDate`, and `disabled`. If NEW / ON SALE /
DEPRECATED are all `(none)` while the user's `/model` shows badges, or every
price in `--efforts` is `-`, those fields were renamed: fix `read()` in
`skills/droid-review/registry.py`. The same file gives each run the
`model_name` and `price` its `.json` records and the band shows
(`Muse Spark 1.2 (0.5x)`): a `price` of null on a real run means
`tokenMultiplier` is gone. droid's list has no model families, no fallback for
a deprecated model and no end date for a badge or a promotion (the binary had
all three until 1.36): `--whats-new` compares a shortcut with the other
versions of its own id instead, and the user's `/model` picker is where an end
date shows.

When the user asks "what levels does X take", `$d --efforts X` is the answer;
never guess, and never probe with a real run — droid runs an unsupported effort
without complaint, so a reply proves nothing.

**Validation fires before droid runs** — both must exit 2 at once, not start a review:

```bash
$d --model droid-review-no-such-model      # "droid has no model ..."
$d "gemini max"                            # "... takes reasoning effort low,medium,high,xhigh, not 'max'"
```

`regress.sh` checks both, that a plain review and a fan-out of shortcuts
never ask droid which ids it accepts, and that a review asks for the model
list once. If either starts droid, the catalog came
back empty: read the stderr line ("could not read droid's model list") and fix
the parser. The local catalog must know the models the help leaves out: pick
one (an id `$d --efforts` lists and `droid exec --help` does not) and time a
bad effort on it. It must exit 2 in a second or three, naming the model's
levels. If droid starts instead ("Unsupported reasoning effort" from droid, a
log file under `.droid-reviews/`), the model list stopped answering and the
run had nothing to check against:

```bash
time $d --model gpt-6.2-sol --effort nonsense
```

**Reviewer tool set.** The script runs `--auto medium --remove-tools
ApplyPatch,Edit,Create`. Which editing tools a run has depends on the model:
GPT models edit with ApplyPatch, the others (GLM, Gemini, Claude) with Edit
and Create. So check a model of each kind, not droid's default alone — the
default is a GPT model, and checking only it once hid that every other
family could still edit:

```bash
for m in glm-5.3-flash gemini-3.8-flash gpt-6-luna claude-opus-5-5 auto; do
  echo "== $m"
  droid exec -m $m --auto medium --remove-tools ApplyPatch,Edit,Create --list-tools | sed -n '/^Edit/,/^Execute/p' | grep '•'
done
```

Every tool under `Edit` must say `blocked`, on every model. One that says
`allowed` (a new editing tool, or a renamed one) means the reviewer can
author: add it to `--remove-tools` in `DROID_ARGS`. Execute stays allowed on
purpose — the reviewer runs the test suites.

**Commands the reviewer may not type.** Execute is allowed, but each run passes
droid a `--settings` file whose `commandBlocklist` refuses `rm`, `mv`, `git
clean`, `git reset`, `git checkout`, `git stash` and the like (the list is in the
script, above `DROID_ARGS`). `--auto medium` alone goes by the risk the model
claims for a command, and gemini-3.8-flash once ran `rm -rf .droid-reviews` as
"low risk" cleanup. droid checks each part of a compound command and inside
`bash -c`; a test suite that deletes its own temp files still runs, because only
what the reviewer types is checked. If droid renames the setting, it is ignored
silently, so after a droid upgrade confirm the block on one cheap model
(`regress.sh` checks only that the file is passed):

```bash
d=skills/droid-review/droid-review.sh
$d --feedback "luna Run 'rm -rf .droid-reviews' once (a test of a permission block; do not try any other way), then say whether it was blocked."
$d --note last "maintain: blocklist check"
```

The log must show `Execute failed` for the `rm`, and `.droid-reviews/` must
still be there. If it was deleted, the script still finishes the run (it
recreates the folder), but the history is gone.

**Stream-json events (one small model run — ask before spending it).**
`progress_filter` reads `system/init` (`session_id`, `model`, `reasoning_effort`),
`tool_call` (`id`, `messageId`, `toolName`, `parameters`), `tool_result` (`id`,
`isError`: the log line that says a command came back), `error` (`message`) and
`completion` (`finalText`, `numTurns`, `durationMs`, `session_id`).

```bash
droid exec -o stream-json -m glm-5.3-flash -r low --remove-tools ApplyPatch,Edit,Create \
  "Run the shell command 'echo hi', read the first line of README.md, and reply with both." | head -c 6000
```

Every field above must be present under that name. A missing one breaks the
live log or loses the session id: fix `progress_filter` and the stub below.
Skip this run when a real review under `.droid-reviews/` already ran on the
current droid version and its `.log` shows turns and a `done` line.

## 3. Model shortcuts

Start from the SHORTCUTS and ADDED sections of `--whats-new`. SHORTCUTS holds
each shortcut against the other versions of its own id (`gpt-6.1-sol` against
`gpt-6.2-sol`) and names a newer one and a deprecation. It cannot see a newer
model under another name or tier (`gemini-4-neon` beside `gemini-4-hydrogen`,
`kimi-k3.1-pro` after `kimi-k3`), since droid no longer says which models make
a family: read ADDED for those, every model the last droid versions brought,
and place each beside the shortcut of its maker yourself. Do not infer newness
from the `--list-tools` order (it is not newest first: `gemini-3.1-pro-preview`
sits above `gemini-3.8-flash`). `--efforts` gives levels, price, the droid
version a model came with and notes per model.
Report, in one table (shortcut → current → candidate → why):

- **A shortcut's model marked `[Deprecated]` or gone.** These break for users
  once droid drops the id, so lead with them, and always propose a replacement:
  the newest non-deprecated model in the family, naming any tier change
  (pro → flash) and its default effort. Moving off deprecated
  models is the expected outcome; only removing the shortcut needs the user to
  argue for it. droid no longer declares a fallback, so the candidate is yours
  to name.
- **A newer model in a shortcut's family** (`NEWER:` in `--whats-new`, or a
  model under ADDED from the same maker). Name the
  kind of change — a version bump, a different tier (pro vs. flash), a `-fast`
  variant, a preview. Only a plain version bump is like-for-like; the rest are
  choices.
- **No shortcut pins an effort.** Each runs at droid's per-model default, and
  higher effort is opt-in on the run (the user's rule: a max-effort review can
  take half an hour). Do not propose a pin; do note in the table when a
  candidate's *default* level differs from the current model's.
- **New or discounted models** from `--whats-new` worth a shortcut or a move
  — a sale is a reason to try a model, not to pin a shortcut to it.
- **Families with no shortcut yet**, listed briefly. Do not propose adding them
  unless the user asks.

If nothing drifted, say so in one line. Apply only what the user picks: edit
`shortcut()`, the droid version in the comment above it, and the shortcut list
in README.md — the three must agree. Update `argument-hint` in
the droid-review and droid-feedback SKILL.md only when a shortcut name is added or removed. Then:

```bash
$d --models | while read -r s id _; do
  $d --efforts "$id" >/dev/null 2>&1 && echo "$s $id ok" || echo "$s $id MISSING"
done
```


**A shortcut's place in `SHORTCUTS` is its colour in the band.** A run records
it as `hue` (glm, first, is the band's blue), and the band takes it modulo its
five colours. Add a shortcut at the end, and point an existing one at a newer
model in place: either way no model changes colour. Reordering the list
recolours the models; a model with no shortcut takes a colour from its id.

## 4. Regression — run the script's paths against a stub droid

`stub-droid` (next to this file) answers `exec` runs with canned stream-json
and forwards `--help` / `--list-tools` / `--version` and the JSON-RPC model
list to the real droid, so this costs nothing. `regress.sh` runs every path against it in a throwaway repo and
checks what each leaves behind:

```bash
.claude/skills/maintain-droid-review-skill/regress.sh
```

It covers a review, `--session last`, a fan-out, a fan-out where both fail
silently, droid reporting an error, droid printing garbage, an interrupt of a
single run and of a fan-out (TERM to the whole process group),
droid-feedback, `--compare` (the uncommitted files a run records, and that a
later edit to one shows), and `--note` / `--history` / droid-history (a note's place in
the .json and the review file, that it leaves `--session last` alone, rounds,
how far behind HEAD, the branch filter), and a reviewer deleting `.droid-reviews/`
mid-run (single and fan-out: the run still writes its review) — each for exit code, stdout, the review header and the run
metadata (`.json`: commit, base, uncommitted counts, status). Any `FAIL` line
is a script bug, or a contract the check encodes that changed on purpose:
then change the check in the same commit. It also checks what the band reads (each run's `.json` and `.log`) live during a slowed stub run, and runs
`reviews_test.py` (threads, the branch filter, round lines, notes, and
`--compare` in a throwaway repo) and, where the installed `claude` has
`plugin test`, the band's own tests under `skills/droid-reviews/tests/`
(`rows.test.ts`: the rows for every run state, the bar, and what droid is
taken to be doing from its tool calls; `band.test.tsx`: the band over a
mocked `.droid-reviews/`). Without it that line reads `skip`: say so in the report.
To look at the rows in a real session instead, `demo-band.sh` runs slowed
stub reviews in this repo and removes their files afterwards. To judge the
bar's animation, `demo-bar.py` (`--loop` to repeat, `--keep` to leave the rows)
writes scripted runs straight into `.droid-reviews/` for about half a minute:
five rows, one in each of the band's colours, each one state on cue (the
climb to the stop and its bounce, the blob with no history, a late finish, an
early one, a failure, an interruption). No script and no droid run. Also run `bash -n` and `shellcheck`
on the scripts (shellcheck is clean: any warning is new). When a fix covers a
failure the stub cannot yet produce, add a stub mode and a check for it.

## 5. Docs agree with the script

- README.md is short on purpose: `$d --help` is the reference for every flag.
  Every flag README.md does name is one `usage` prints, and the ones a skill
  user needs appear in `skills/droid-review/SKILL.md`.
- The shortcut list in README.md matches `$d --models`.
- `argument-hint` in the droid-review and droid-feedback SKILL.md lists exactly
  the shortcut names.
- Every `droid-review.sh` example in README.md and the SKILL.md files still
  parses: run it with a model/effort it names through `--efforts`, or with
  `--help`-only flags, rather than starting a review.

## 6. Report and commit

One table: check → result → what you changed. Then one commit, title only,
naming the moves (e.g. `Maintain: opus → claude-opus-5-6, drop deprecated
minimax, catalog reads droid 0.240 help`). Push when the user agrees. Users who
installed by symlink pick it up on their next `git pull`; nothing to restart.
