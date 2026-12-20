#!/usr/bin/env bash
# Ask Factory's droid for a second opinion on this branch, non-interactively,
# and save it as markdown your main coding agent can triage. No copy-paste
# between two chat windows.
#
#   droid-review.sh                       # droid's /review on this branch vs the default branch
#   droid-review.sh "the auth changes"    # same, with something to weight
#   droid-review.sh --feedback "<ask>"    # not /review: the ask alone, as typed; --base/--uncommitted point it at a change
#   droid-review.sh --base origin/main
#   droid-review.sh --uncommitted         # only the working tree
#   droid-review.sh luna                  # a shortcut: gpt-6-luna at droid's default effort
#   droid-review.sh "gemini the auth changes"   # shortcut, then the emphasis
#   droid-review.sh "luna max"            # shortcut at an effort you name (higher is opt-in)
#   droid-review.sh --model glm-5.2 --effort max
#   droid-review.sh --models              # list the shortcuts and exit
#   droid-review.sh --efforts [model]     # every model's effort levels, default, price and the droid version it came with, or one's
#   droid-review.sh --whats-new           # models droid marks new, on sale or deprecated, and the models each droid version added
#   droid-review.sh --models gemini,luna,grok "<ask>"   # the same ask on each, in parallel
#   droid-review.sh --models gemini,luna,grok:low "<ask>"   # grok at low effort, the others at their defaults
#   droid-review.sh "gemini,luna the auth changes"      # same fan-out, as the first word
#   droid-review.sh --checks docs/testing.md   # inline a file listing how to verify this repo
#   droid-review.sh --session <id> "re-check the fixes in HEAD"
#   droid-review.sh --session last        # the newest review's session, by file
#   droid-review.sh --history [--all]     # this branch's reviews (--all: every branch), rounds and notes
#   droid-review.sh --note <review|session|last> "<what you did about it>"
#   droid-review.sh --compare [review|session|last]   # a review against the repo now
#
# A continuation runs on the model and effort that wrote the review, read from
# the review file's header, so the reviewer that raised a finding is the one
# that grades the fix. Name a model (shortcut, --model, first word) to override.
#
# The positional argument is what you are asking droid for this time: emphasis
# on top of /review, the whole ask under --feedback, or the re-check
# instruction with --session. Its first word picks the model when it is exactly
# a shortcut (--models) or a droid model id, and the word after that sets the
# reasoning effort when it is exactly an effort level. --model wins over both.
# Without a model the default is glm. A shortcut at droid's default effort
# starts at once, with nothing asked of droid first. An effort you name is
# checked against the levels the model supports, and a model id that is not a
# shortcut against the ids this droid install knows, before droid runs;
# --efforts lists both.
#
# Env overrides: DROID_REVIEW_BASE, DROID_REVIEW_MODEL, DROID_REVIEW_EFFORT.
#
# Needs: droid (https://docs.factory.ai/droid-cli/quickstart), git, python3.
#
# Prints two lines on stdout: the review file path and the droid session id.
# Exit 0 when droid finished; non-zero when it did not (auth, model, timeout).
# The review lands in .droid-reviews/ (which ignores itself in git) as markdown,
# next to a .log of the same name that droid's progress streams into while it
# runs (one line per tool call: elapsed, turn, tool and target) — tail it to
# watch — and a .json of the run: status (running/ok/failed/interrupted), start
# and finish, the commit, branch and base it reviewed, and the uncommitted
# changes it saw. Compare those with the repo now to tell how fresh it is; the
# review file's header says the same in words.
#
# --history lists the reviews on this branch, newest first, each with its
# re-checks: when each round ran, how it ended, the commit it reviewed and how
# far HEAD has moved since. --note records one line on a finished review (the
# file, a session id for its newest round, or last): what the agent that
# triaged it did about it. It goes in the .json and under "## Response" in the
# review file, and --history shows it under its round.
#
# --compare (default: last) sets a finished review against the repo as it is
# now, with no model run: the files changed since, committed or not (staged,
# unstaged and untracked all count), and for each file:line the review cites,
# whether this branch changed that line (if not, the finding is about code
# that was already there) and whether it has changed since the review.
#
# Fan-out: --models a,b,c (or a comma list as the ask's first word) runs one
# child of this script per model, in parallel, each with that model's shortcut
# effort (--effort applies to all). --models alone lists the shortcuts, as
# before. --session and --model take one model, so they do not combine with it.
# stderr shows a status board: redrawn in place on a terminal, else one line
# per state change (started, a new turn at most every 30s, finished/failed).
# stdout gets one "model<TAB>status<TAB>path<TAB>session" line per model
# (status ok, failed or interrupted; path is the result, or the .log when there
# is none), then last the index file .droid-reviews/<stamp>-<branch>-multi.md
# tabling every run. Exit 0 when at least one model succeeded. Ctrl-C stops the
# runs still going and keeps the finished ones.
#
# droid runs here at `--auto medium`, so inside your repo it can build, run
# tests, install packages, make network requests and commit locally. That is
# the point — a finding backed by a command it ran beats one read off the diff.
# Its file-editing tools (ApplyPatch, Edit, Create) are removed so it cannot
# edit your files.
#
# No config files. How to test and verify the repo is read from its instructions
# file (AGENTS.md / CLAUDE.md), which droid loads by itself; --checks <path>
# inlines a specific file instead, for a repo that keeps that list elsewhere.
set -euo pipefail

# The whole script is one { ... } block ending in exit: bash reads a script as it
# runs it, so without this an edit to the file (a git pull, a shortcut moved)
# lands in runs already in flight, mid-line.
{

usage() { sed -n '2,/^set -/p' "$0" | sed -n 's/^# \{0,1\}//p'; }
die()   { echo "$*" >&2; exit 2; }
need()  { [ $# -ge 2 ] || die "$1 needs a value (--help for usage)"; }

ORIG_PWD="$PWD"
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"   # fan-out children re-run it
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || true

# Shortcuts: name → model. None pins an effort: each runs at droid's per-model
# default (--efforts shows it), and a higher one is opt-in, named on the run
# ("luna max"), because a max-effort review can take half an hour. The family
# names (fable, opus, sonnet, astra, sol, grok, qwen, kimi, deepseek, argon, muse, nemotron, haiku, beam, mistral, ergo) point at the newest
# model in the family as of droid 1.38.0 — move them when droid ships a newer one.
SHORTCUTS="glm gemini luna auto fable opus sonnet astra sol grok qwen kimi deepseek argon muse nemotron haiku luna-fast beam carbon hydrogen gemini-flash mistral neon ergo helium"
shortcut() {
  case "$1" in
    glm)    echo "glm-5.3-flash" ;;
    gemini) echo "gemini-4-hydrogen" ;;
    luna)   echo "gpt-6-luna" ;;
    auto)   echo "auto" ;;
    fable)  echo "claude-fable-5.2" ;;
    opus)   echo "claude-opus-5-5" ;;
    sonnet) echo "claude-sonnet-5-5" ;;
    astra)  echo "gpt-6.3-astra" ;;
    sol)    echo "gpt-6.2-sol" ;;
    grok)   echo "grok-4.7" ;;
    qwen)   echo "qwen3.8-max" ;;
    kimi)   echo "kimi-k3.1-pro" ;;
    deepseek) echo "deepseek-v4.1-flash-1017" ;;
    argon)  echo "gemini-4-argon" ;;
    muse)   echo "muse-spark-1.3" ;;
    nemotron) echo "nemotron-3.5-super" ;;
    haiku)  echo "claude-haiku-5-5" ;;
    luna-fast) echo "gpt-6-luna-fast" ;;
    beam)   echo "beam-1.0" ;;
    carbon) echo "gemini-4-carbon" ;;
    hydrogen) echo "gemini-4-hydrogen" ;;
    gemini-flash) echo "gemini-3.8-flash" ;;
    mistral) echo "mistral-large-4" ;;
    neon)   echo "gemini-4-neon" ;;
    ergo)   echo "ergo-1.0" ;;
    helium) echo "gemini-helium" ;;
    *) return 1 ;;
  esac
}
is_effort() {
  case "$1" in off|none|minimal|low|medium|high|xhigh|max) return 0 ;; esac
  return 1
}
# A model may carry its own effort after a colon: grok:low. In a list that is
# how one model runs at another level than the rest (grok at its default
# effort can take ten minutes where the others take two). An id may hold
# colons of its own (custom:gpt-5-codex-0), so only a last part that is an
# effort level is one: custom:gpt-5-codex-0:low.
entry_effort() {   # the effort an entry names, or nothing
  if [[ "$1" == *:* ]] && is_effort "${1##*:}"; then echo "${1##*:}"; fi
}
entry_model() {    # the entry without it
  if [[ "$1" == *:* ]] && is_effort "${1##*:}"; then echo "${1%:*}"; else echo "$1"; fi
}

# droid's model catalog: one "<id> <efforts> <default>" line per model, efforts
# comma-separated, "-" for no reasoning setting and "?" when droid gives no
# details (default "-" when unknown). Ids and efforts come from droid's own
# model list (droid.list_models over JSON-RPC, what its /model picker shows:
# see registry.py), and for a model that leaves out, from `droid exec --help`,
# which lags behind (new models missing, retired ones kept). Empty if every
# format changed, in which case a run that names no effort goes ahead
# unchecked, and one that names an effort stops (see the effort check).
#
# `catalog` asks droid for the list afresh (two seconds): the listings
# (--efforts, --whats-new) and the last word on "no such model". Only when
# droid gives no list does it fall back to the ids `droid exec` prints when
# handed an unknown one, which takes ten seconds or more. `catalog local` is
# what a run uses, to check a model or an effort and to learn the model's
# default effort: the ids in the help plus the model list as kept for an hour.
# That covers every id droid accepts.
catalog() {
  HELP="$(droid exec --help 2>/dev/null || true)" LOCAL="${1:-}" HERE="$(dirname "$SELF")" \
  python3 -c '
import os, re, subprocess, sys
section, ids, details = None, [], {}
for line in os.environ["HELP"].splitlines():
    if line and not line[0].isspace():
        section = line.strip()
        continue
    if section in ("Available Models:", "Custom Models:"):
        m = re.match(r"\s+(\S+)\s{2,}(.+)$", line)
        if m:
            ids.append((m.group(1), re.sub(r" \(default\)$", "", m.group(2).strip())))
    elif section == "Model details:":
        m = re.match(r"\s+- (.+): supports reasoning: (\w+); supported: \[([^\]]*)\]; default: (\w+)", line)
        if m:
            efforts = m.group(3).replace(" ", "") if m.group(2) == "Yes" else "-"
            details[m.group(1)] = (efforts, m.group(4) if m.group(2) == "Yes" else "-")
efforts = {model_id: details[name] for model_id, name in ids if name in details}
sys.dont_write_bytecode = True   # no __pycache__ beside the installed skill
sys.path.insert(0, os.environ["HERE"])
import registry
built = {m["id"]: registry.levels(m) for m in registry.models(fresh=not os.environ["LOCAL"])}
accepted, listing, said = list(built) if not os.environ["LOCAL"] else [], False, ""
if not os.environ["LOCAL"] and not built:
    try:
        said = subprocess.run(("droid", "exec", "-m", "droid-review-no-such-model", "--list-tools"),
                              capture_output=True, text=True, timeout=120).stderr
    except (OSError, subprocess.SubprocessError):
        pass
for line in said.splitlines():
    if re.match(r"Available (built-in|custom) models:$", line):
        listing = True
    elif listing and line.strip():
        for entry in line.split(","):
            model_id = entry.split()[0] if entry.split() else ""
            if model_id and model_id not in accepted:
                accepted.append(model_id)
        listing = False
known = [model_id for model_id, _ in ids]
if os.environ["LOCAL"]:
    known += [model_id for model_id in built if model_id not in known]
for model_id in accepted or known:
    print(model_id, *built.get(model_id) or efforts.get(model_id) or ("?", "-"))
'
}

# The default branch, as a ref that actually resolves here: origin/HEAD when
# the clone knows it, else the first of origin/main, origin/master, main,
# master that exists. Keep the remote form — a worktree or CI checkout may
# have no local branch of that name, and a stale local one diffs against old
# commits. DROID_REVIEW_BASE or --base overrides.
default_base() {
  local ref
  if ref="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)"; then
    echo "$ref"; return
  fi
  for ref in origin/main origin/master main master; do
    git rev-parse --verify -q "$ref" >/dev/null && { echo "$ref"; return; }
  done
  echo "main"
}

MODE="review"
BASE="${DROID_REVIEW_BASE:-}"
MODEL="${DROID_REVIEW_MODEL:-}"
NAMED_MODEL=""   # set when the caller named one; a continuation then keeps it
EFFORT=""
SCOPE="branch"   # feedback: "none" unless --base or --uncommitted points it at a change
BASE_GIVEN=""
CHECKS=""
SESSION=""
MODELS=""        # comma list: fan out, one child run per model
EFFORTS=""       # --efforts: list levels instead of running ("all" or a model)
WHATS_NEW=""     # --whats-new: new, discounted and deprecated models and what each droid version added, then exit
ALL=""           # --all: --history on every branch
HISTORY=""       # --history: list this repo's reviews, then exit (--all: every branch)
NOTE=()          # --note <review> <text>: record what was done about a review
COMPARE=""       # --compare [review]: a review against the repo now, then exit
ASK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base)    need "$@"; BASE="$2"; BASE_GIVEN=1; shift 2 ;;
    --model)   need "$@"; MODEL="$2"; NAMED_MODEL=1; shift 2 ;;
    --effort)  need "$@"; EFFORT="$2";  shift 2 ;;
    --checks)  need "$@"; CHECKS="$2";  shift 2 ;;
    --session) need "$@"; SESSION="$2"; shift 2 ;;
    --feedback) MODE="feedback";        shift ;;
    --uncommitted) SCOPE="uncommitted"; shift ;;
    --models)
      # A value that looks like a model list fans out; alone, before another
      # flag, or before a sentence, it lists the shortcuts as it always did.
      case "${2:-}" in
        ""|-*|*[[:space:]]*) ;;
        *) MODELS="$2"; shift 2; continue ;;
      esac
      for s in $SHORTCUTS; do printf '%-9s %s\n' "$s" "$(shortcut "$s")"; done
      exit 0 ;;
    --efforts)
      case "${2:-}" in ""|-*) EFFORTS="all"; shift ;; *) EFFORTS="$2"; shift 2 ;; esac ;;
    --whats-new) WHATS_NEW=1; shift ;;
    --history) HISTORY="history"; shift ;;
    --all)     ALL=1; shift ;;
    --compare)
      case "${2:-}" in ""|-*) COMPARE="last"; shift ;; *) COMPARE="$2"; shift 2 ;; esac ;;
    --note)
      [ $# -ge 3 ] || die "--note needs a review and a line: --note last \"fixed 2, rejected 1 as a false positive\""
      NOTE=("$2" "$3"); shift 3 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $1 (--help for usage)" ;;
    *) ASK="${ASK:+$ASK }$1"; shift ;;
  esac
done

# --efforts and --whats-new answer "which model, at what level" without a git
# repo or a run. Both show what droid's /model picker shows beside each model
# (registry.py): the "new" badge, a promotion's label with the price it leaves,
# and a deprecation date. And this skill's own record, models-since.txt: the
# droid version each model was first seen on, which is how a new model or a new
# version of one is told from the rest.
if [ -n "$EFFORTS" ] || [ -n "$WHATS_NEW" ]; then
  command -v droid >/dev/null || die "droid CLI not installed"
  CAT="$(catalog || true)"
  [ -n "$CAT" ] || die "could not read droid's model list"
  SC="$(for s in $SHORTCUTS; do echo "$s $(shortcut "$s")"; done)"
  want="$(shortcut "$EFFORTS" || echo "$EFFORTS")"
  CAT="$CAT" SC="$SC" HERE="$(dirname "$SELF")" DROID_VERSION="$(droid --version 2>/dev/null || true)" python3 -c '
import datetime as dt, os, sys
mode, want = sys.argv[1:3]
now = dt.datetime.now(dt.timezone.utc)
cat = [l.split() for l in os.environ["CAT"].splitlines() if l.strip()]
names = {}
for l in os.environ["SC"].splitlines():
    s, mid = l.split()
    names.setdefault(mid, []).append(s)
sys.dont_write_bytecode = True   # no __pycache__ beside the installed skill
sys.path.insert(0, os.environ["HERE"])
import registry
info, since = registry.read(), registry.since()   # the catalog has just asked droid afresh
droid_version = os.environ.get("DROID_VERSION") or "?"
fmt = lambda x: ("%g" % x) + "x"
def price(mid):
    p = registry.price(info.get(mid))
    return "-" if p is None else fmt(p)
def notes(mid):
    i, out = info.get(mid) or {}, []
    if i.get("new"):
        out.append(i["new"])
    if i.get("promo"):
        out.append(i["promo"])
    if i.get("dep"):
        out.append("deprecated " + i["dep"])
    if i.get("disabled"):
        out.append("disabled")
    return "; ".join(out)
sc = lambda mid: ",".join(names.get(mid, []))
if mode == "efforts":
    rows = [r for r in cat if want == "all" or r[0] == want]
    if not rows:
        sys.exit(1)
    print("%-28s %-8s %-38s %-12s %-7s %-8s %s" % ("model", "default", "supported", "shortcut", "price", "since", "notes"))
    for mid, levels, default in rows:
        levels = {"-": "(no reasoning setting)", "?": "(droid gives none)"}.get(levels, levels)
        print(("%-28s %-8s %-38s %-12s %-7s %-8s %s" % (mid, default, levels, sc(mid), price(mid), since.get(mid, "-"), notes(mid))).rstrip())
    sys.exit(0)
accepted = [r[0] for r in cat]
usable = [m for m in accepted if not m.startswith("custom:") and not (info.get(m) or {}).get("disabled")]
def section(title, pick, line):
    hits = [m for m in accepted if pick(info.get(m) or {})]
    print(title)
    for m in hits:
        print("  %-26s %-14s %s" % (m, sc(m) or "-", line(m, info[m])))
    if not hits:
        print("  (none)")
    print()
print("droid models as of %s UTC (droid %s), from the /model picker data\n" % (now.strftime("%Y-%m-%d %H:%M"), droid_version))
section("NEW (droid badges these)", lambda i: i.get("new"), lambda m, i: i["new"])
section("ON SALE", lambda i: i.get("promo"), lambda m, i: "%s: %s now" % (i["promo"], price(m)))
section("DEPRECATED", lambda i: i.get("dep"), lambda m, i: "since " + i["dep"])

# What came with which droid version, newest first: the models this install
# lists that the record does not have yet (a droid newer than the last maintain
# pass), then the last three versions the record has.
def older(mid):
    """The versions of this model that were there before it, and whose shortcut that is."""
    mine = registry.name_and_version(mid)
    if not mine:
        return ""
    prev = [(nv[1], m) for m in usable if m != mid and (nv := registry.name_and_version(m)) and nv[0] == mine[0] and nv[1] < mine[1]]
    if not prev:
        return ""
    m = max(prev)[1]
    return "newer version of %s%s" % (m, " (%s)" % sc(m) if sc(m) else "")
groups = {}
for m in usable:
    v = since.get(m)
    if v != "-":
        groups.setdefault(v, []).append(m)
print("ADDED, by the droid version each model was first recorded on")
shown = ([None] if None in groups else []) + sorted((v for v in groups if v), key=registry.version_key, reverse=True)[:3]
for v in shown:
    print("  droid %s" % (v or "%s, not recorded yet (newer than this skill)" % droid_version))
    for m in groups[v]:
        print(("    %-26s %-14s %s" % (m, sc(m) or "-", older(m))).rstrip())
if not shown:
    print("  (none)")
print()

# droid 1.36 no longer says which models make a family, so a shortcut is held
# against the other versions of its own id (gpt-6.1-sol against gpt-6.2-sol).
# A newer model under another name or tier (gemini-4-neon beside
# gemini-4-hydrogen) shows under ADDED, not here.
print("SHORTCUTS, each against the other versions of its model")
for l in os.environ["SC"].splitlines():
    s, mid = l.split()[:2]
    newer = registry.newer_versions(mid, usable)
    verdict = "NEWER: " + ", ".join(newer) if newer else "no newer version"
    if mid not in accepted:
        verdict = "GONE: droid does not take this id" + ("; " + verdict if newer else "")
    elif (info.get(mid) or {}).get("dep"):
        verdict += "; DEPRECATED since " + info[mid]["dep"]
    v = since.get(mid)
    print(("  %-12s %-26s %-10s %s" % (s, mid, "" if v in (None, "-") else "(" + v + ")", verdict)).rstrip())
' "$([ -n "$WHATS_NEW" ] && echo new || echo efforts)" "${want:-all}" \
    || die "droid has no model '$EFFORTS' (shortcuts: $SHORTCUTS)"
  exit 0
fi

[ -n "$ROOT" ] || die "not a git repository: $ORIG_PWD"
cd "$ROOT"

# --history, --note and --compare read and write .droid-reviews/ only; no droid needed.
[ -z "$ALL" ] || [ -n "$HISTORY" ] || die "--all goes with --history"
if [ -n "$HISTORY" ]; then
  exec python3 "$(dirname "$SELF")/reviews.py" history ${ALL:+--all}
fi
if [ ${#NOTE[@]} -gt 0 ]; then
  exec python3 "$(dirname "$SELF")/reviews.py" note "${NOTE[0]}" "${NOTE[1]}"
fi
if [ -n "$COMPARE" ]; then
  # A review file named from where the command was typed.
  [ ! -f "$ORIG_PWD/$COMPARE" ] || COMPARE="$ORIG_PWD/$COMPARE"
  exec python3 "$(dirname "$SELF")/reviews.py" compare "$COMPARE"
fi
# Feedback is the ask alone, as droid would take it typed in: no change to
# look at, unless --base or --uncommitted names one.
[ "$MODE" = "feedback" ] && [ "$SCOPE" = "branch" ] && [ -z "$BASE_GIVEN" ] && SCOPE="none"
[ -n "$BASE" ] || [ "$SCOPE" = "none" ] || BASE="$(default_base)"

command -v droid >/dev/null || \
  die "droid CLI not installed: https://docs.factory.ai/droid-cli/quickstart"
command -v python3 >/dev/null || die "python3 not found (used to parse droid's JSON)"

# The catalog is read before a run's files are written only when the run has
# something to check against it: a word that may be a model id, or an effort.
# A shortcut at droid's default effort has nothing to check, so its files (and
# its row in the band) are there at once; it reads the catalog afterwards, for
# the model's default effort to hand droid.
# A fan-out child is handed what its parent read rather than reading it again.
CATALOG="${_DROID_REVIEW_CATALOG:-}"
CATALOG_READ="${CATALOG:+1}"
load_catalog() {   # not in a subshell: it sets CATALOG
  [ -z "$CATALOG_READ" ] || return 0
  CATALOG_READ=1
  CATALOG="$(catalog local || true)"
  [ -n "$CATALOG" ] || echo "could not read droid's model list; skipping model checks" >&2
}
catalog_entry() { printf '%s\n' "$CATALOG" | awk -v m="$1" '$1 == m { print $2; exit }'; }
# Is $1 an id droid takes? What this install lists, and only for an id it does
# not list, droid's own answer (slow, once): the registry may stop being
# readable, and "no such model" should be droid's word, not a guess.
CATALOG_FULL=""
known_model() {
  local full
  load_catalog
  [ -z "$(catalog_entry "$1")" ] || return 0
  [ -z "$CATALOG_FULL" ] || return 1
  CATALOG_FULL=1
  full="$(catalog || true)"
  [ -z "$full" ] || CATALOG="$full"
  [ -n "$(catalog_entry "$1")" ]
}
# An id a shortcut points at is known without asking.
is_shortcut_target() {
  local s
  for s in $SHORTCUTS; do [ "$(shortcut "$s")" != "$1" ] || return 0; done
  return 1
}

# The ask's first word picks the model when it is exactly a shortcut or a model
# id, and the next word the effort when it is exactly an effort level. The rest
# of the ask is left as typed, newlines included.
drop_word() { ASK="${ASK#"$1"}"; ASK="${ASK#"${ASK%%[![:space:]]*}"}"; }
# Is a word of the ask a model? A shortcut is. So is an id this install lists,
# but an ask mostly starts with ordinary words, and those must cost nothing:
# only a word shaped like an id (a digit in it: gpt-6.1-sol, custom:x-0) is
# looked up, and put to droid if the install does not list it. The few ids
# without a digit (inkling) are looked up in what the install lists and never
# put to droid, so that an id is not taken for a word and run on the default
# model, and a word costs no more than the help and the kept model list.
is_model() {
  ! shortcut "$1" >/dev/null || return 0
  if [[ "$1" =~ ^[a-z][a-z0-9.:-]*[0-9][a-z0-9.:-]*$ ]]; then
    load_catalog
    [ -z "$(catalog_entry "$1")" ] || return 0
    known_model "$1"
  elif [[ "$1" =~ ^[a-z][a-z-]*$ ]]; then
    load_catalog
    [ -n "$(catalog_entry "$1")" ]
  else
    return 1
  fi
}
# Stop on names in a model list that are no model: every one of them, the
# ids droid lists that each could have meant, and where to find the rest.
no_such_models() {   # no_such_models <the list as typed> <name>...
  local list="$1" m near; shift
  # droid's own list, though it takes ten seconds: it has the newest models
  # first and none it has retired, and this is the one place to be right.
  known_model "$1" || true
  for m in "$@"; do
    near="$(printf '%s\n' "$CATALOG" | awk -v m="$m" 'index($1, m) && n < 4 { printf "%s%s", sep, $1; sep = ", "; n++ }')"
    echo "no model '$m' in $list${near:+ (did you mean $near?)}" >&2
  done
  echo "shortcuts: $SHORTCUTS" >&2
  die "every id droid takes: $(basename "$SELF") --efforts"
}
# A comma list of models as the first word is a fan-out, like --models. A
# list where some names are models and some are not is a mistake in the
# command, not an ask: say so rather than run it all as text on the default
# model. With no model in it at all, it is just how the ask begins.
#
# A list is split on its commas unquoted, so it may hold only what a model id
# can: a `*` or `?` in it would otherwise be matched against the files here,
# and a file's name put to droid as a model. A first word with anything else
# in it is how the ask begins; --models with anything else is refused.
MODEL_LIST='^[A-Za-z0-9._:/@-]+(,[A-Za-z0-9._:/@-]*)*$'
[ -z "$MODELS" ] || [[ "$MODELS" =~ $MODEL_LIST ]] || \
  die "--models takes model names joined by commas, not '$MODELS' (shortcuts: $SHORTCUTS)"
WORD_EFFORT=""
first="${ASK%%[[:space:]]*}"
if [ -z "$MODELS" ] && [ -z "$NAMED_MODEL" ] && [[ "$first" == *,* ]] && [[ "$first" =~ $MODEL_LIST ]]; then
  known=0; unknown=()
  for m in ${first//,/ }; do
    if is_model "$(entry_model "$m")"; then known=$((known + 1)); else unknown+=("$m"); fi
  done
  if [ "$known" -gt 0 ] && [ ${#unknown[@]} -gt 0 ]; then
    no_such_models "$first" "${unknown[@]}"
  elif [ "$known" -gt 0 ]; then
    MODELS="$first"; drop_word "$MODELS"
  fi
fi
if [ -n "$MODELS" ]; then
  [ -z "$NAMED_MODEL" ] || die "--model names one model; list them all in --models instead"
  [ -z "$SESSION" ] || die "--session continues one model's session; run it without --models"
  # Children get --model, so a model word left in the ask would reach droid as text.
  word="${ASK%%[[:space:]]*}"
  if [ -n "$word" ] && is_model "$word"; then
    die "'$word' is a model; name the models in --models only (effort: --effort for all of them, model:effort for one)"
  fi
  unknown=()
  for m in ${MODELS//,/ }; do
    id="$(entry_model "$m")"
    ! shortcut "$id" >/dev/null || continue
    known_model "$id" || [ -z "$CATALOG" ] || unknown+=("$m")
  done
  [ ${#unknown[@]} -eq 0 ] || no_such_models "$MODELS" "${unknown[@]}"
  # Every effort named, a model's own or --effort for the rest, is checked
  # here: a child that turned its effort down would fail alone while the others
  # ran, and the batch would have to be paid for again. A model whose levels
  # droid does not give is left to its child, which stops.
  bad=()
  for m in ${MODELS//,/ }; do
    e="$(entry_effort "$m")"; e="${e:-$EFFORT}"
    [ -n "$e" ] || continue
    id="$(entry_model "$m")"; id="$(shortcut "$id" || echo "$id")"
    load_catalog
    supported="$(catalog_entry "$id")"
    case "$supported" in
      ""|\?) ;;
      -) bad+=("$id has no reasoning effort setting; drop '$e'") ;;
      *) case ",$supported," in
           *",$e,"*) ;;
           *) bad+=("$id takes reasoning effort $supported, not '$e'") ;;
         esac ;;
    esac
  done
  if [ ${#bad[@]} -gt 0 ]; then
    for m in "${bad[@]}"; do echo "$m" >&2; done
    die "no run started; a model takes its own effort as model:effort (grok:low), --effort is for the rest"
  fi
elif [ -z "$MODEL" ] && [ -n "$ASK" ]; then
  word="${ASK%%[[:space:]]*}"
  if [ -n "$(entry_effort "$word")" ] && is_model "$(entry_model "$word")"; then
    # grok:low, as in a list.
    MODEL="$(entry_model "$word")"; WORD_EFFORT="$(entry_effort "$word")"; NAMED_MODEL=1; drop_word "$word"
  elif is_model "$word"; then
    MODEL="$word"; NAMED_MODEL=1; drop_word "$word"
    word="${ASK%%[[:space:]]*}"
    if [ -n "$word" ] && is_effort "$word"; then WORD_EFFORT="$word"; drop_word "$word"; fi
  fi
fi

# A continuation keeps the reviewer that wrote the review: every review file's
# header records the model and effort beside the session id. `last` is the
# newest file; an id is looked up across the files. A model the caller named
# wins; a session no file records runs on the default and says so.
SESSION_EFFORT=""
# The review files, last written first. Their names are this script's own
# (a stamp, the branch, the model), so listing them with ls is safe.
# shellcheck disable=SC2012
newest_first() { ls -t .droid-reviews/*.md 2>/dev/null || true; }
if [ -n "$SESSION" ]; then
  if [ "$SESSION" = "last" ]; then
    # Skip fan-out indexes: they table several sessions and record none.
    SESSION_FILE="$(newest_first | while IFS= read -r f; do
      if [[ "$f" != *-multi.md ]]; then printf '%s\n' "$f"; break; fi
    done)"
    [ -n "$SESSION_FILE" ] || die "no review under .droid-reviews/ to continue"
    SESSION="$(sed -n 's/^- session: //p' "$SESSION_FILE" | head -1)"
    [ -n "$SESSION" ] || die "$SESSION_FILE has no session id"
  else
    # One file at a time: handed no files at all, grep would wait on stdin.
    SESSION_FILE="$(newest_first | while IFS= read -r f; do
      if grep -qx -- "- session: $SESSION" "$f" 2>/dev/null; then printf '%s\n' "$f"; break; fi
    done)"
  fi
  if [ -n "$SESSION_FILE" ]; then
    echo "continuing $SESSION_FILE ($SESSION)" >&2
    if [ -z "$NAMED_MODEL" ]; then
      header="$(sed -n 's/^- model: //p' "$SESSION_FILE" | head -1)"  # "<id> (reasoning <level|droid default>)"
      [ -n "$header" ] || die "$SESSION_FILE has no model line; name one (--model)"
      MODEL="${header%% *}"
      level="${header#*(reasoning }"; level="${level%)}"
      [ "$level" = "droid default" ] || SESSION_EFFORT="$level"
    fi
  else
    echo "no review under .droid-reviews/ records session $SESSION; running on ${MODEL:-glm}" >&2
  fi
fi

# Effort, most specific first: --effort, the word after the model, the session's
# level, DROID_REVIEW_EFFORT, then droid's per-model default.
# A fan-out leaves all of this to its children, one model each.
if [ -z "$MODELS" ]; then
  MODEL="$(shortcut "${MODEL:-glm}" || echo "$MODEL")"
  EFFORT="${EFFORT:-${WORD_EFFORT:-${SESSION_EFFORT:-${DROID_REVIEW_EFFORT:-}}}}"
fi

# droid runs an effort a model does not take without a word, at some other
# level. So a named effort that cannot be checked (droid gave no levels for the
# model, or no model list at all) stops the run rather than paying for one at a
# level nobody asked for. DROID_REVIEW_UNCHECKED_EFFORT=1 lets it through.
unchecked_effort() {
  [ -z "${DROID_REVIEW_UNCHECKED_EFFORT:-}" ] || return 0
  die "could not check that $MODEL takes reasoning effort '$EFFORT': $1. Not started, because droid runs an effort a model does not take without saying so. Drop the effort to run at the model's default, or set DROID_REVIEW_UNCHECKED_EFFORT=1 to run anyway; if this persists, droid changed how it lists models (the maintain skill has the checks)"
}
CHECK=""
if [ -z "$MODELS" ] && { [ -n "$EFFORT" ] || ! is_shortcut_target "$MODEL"; }; then
  CHECK=1; known_model "$MODEL" || true
fi
[ -z "$CHECK" ] || [ -n "$CATALOG" ] || [ -z "$EFFORT" ] || unchecked_effort "droid gave no model list"
if [ -n "$CHECK" ] && [ -n "$CATALOG" ]; then
  supported="$(catalog_entry "$MODEL")"
  [ -n "$supported" ] || \
    die "droid has no model '$MODEL' (shortcuts: $SHORTCUTS; every id: droid exec -m x --list-tools)"
  if [ -n "$EFFORT" ]; then
    case "$supported" in
      -) die "$MODEL has no reasoning effort setting; drop '$EFFORT'" ;;
      \?) unchecked_effort "droid lists the model without its levels" ;;
      *) case ",$supported," in
           *",$EFFORT,"*) ;;
           *) die "$MODEL takes reasoning effort $supported, not '$EFFORT'" ;;
         esac ;;
    esac
  fi
fi

if [ "$MODE" = "feedback" ] && [ -z "$SESSION" ] && [ -z "$ASK" ]; then
  die "--feedback needs an ask: droid-feedback.sh \"<what you want droid to look at>\""
fi

# --checks takes a path as typed (relative to where you ran this, or the repo).
if [ -n "$CHECKS" ]; then
  if   [ -f "$CHECKS" ];           then :   # absolute, or relative to the repo root
  elif [ -f "$ORIG_PWD/$CHECKS" ]; then CHECKS="$ORIG_PWD/$CHECKS"
  else die "checks file '$CHECKS' not found"
  fi
fi

OUT_DIR=".droid-reviews"
# Makes the folder, again if something deleted it mid-run (a reviewer once
# "cleaned up" with rm -rf), before each file is claimed in it. The claims retry
# under a new name until one is free; in a folder that cannot be written, or is
# gone, none ever is, so that is checked first. The folder ignores itself, so no
# repo needs a .gitignore line for it.
out_dir() {
  mkdir -p "$OUT_DIR" 2>/dev/null
  [ -w "$OUT_DIR" ] || die "cannot write to $ROOT/$OUT_DIR: check its permissions"
  [ -e "$OUT_DIR/.gitignore" ] || echo '*' > "$OUT_DIR/.gitignore"
}
out_dir
# A line appended to a run's log, also after the folder was deleted. Used where
# the run is ending (an interrupt): a failure here must not stop the cleanup.
log_line() {
  { mkdir -p "$OUT_DIR" && { [ -e "$OUT_DIR/.gitignore" ] || echo '*' > "$OUT_DIR/.gitignore"; } &&
    echo "$2" >> "$1"; } 2>/dev/null || true
}
STAMP="${_DROID_REVIEW_STAMP:-$(date +%Y%m%d-%H%M%S)}"   # a fan-out shares one stamp
BRANCH="$(git branch --show-current | tr '/' '-')"
# The model is in the name so parallel runs on different models are told apart at a
# glance; the file itself is claimed just before writing (see claim_out below).
MODEL_TAG="$(printf '%s' "${MODEL:-glm}" | tr -c 'A-Za-z0-9.-' '-')"
OUT_BASE="$OUT_DIR/${STAMP}-${BRANCH:-detached}-${MODEL_TAG}"
OUT="$OUT_BASE.md"

# Claim OUT atomically (noclobber), adding -2, -3 ... if a run that started the same
# second with the same model already took it. Without this, parallel runs overwrote
# each other's reviews.
claim_out() {
  local n=2
  while out_dir; ! ( set -C; : > "$OUT" ) 2>/dev/null; do
    OUT="$OUT_BASE-$n.md"
    n=$((n + 1))
  done
}

WHAT=""
if [ "$SCOPE" = "none" ]; then
  :
elif [ "$SCOPE" = "uncommitted" ]; then
  WHAT="the uncommitted changes in the working tree"
  WHAT+=" (\`git diff\` and \`git diff --cached\`, plus untracked files)"
else
  git rev-parse --verify -q "$BASE" >/dev/null || die "base ref '$BASE' does not exist"
  WHAT="this branch against $BASE: \`git diff $BASE...HEAD\` plus any uncommitted changes"
fi

# Claim the live log the same way, at start. A suffix it needs moves OUT_BASE
# with it, so the review and its log keep one name.
claim_log() {
  local n=2 base="$OUT_BASE"
  LOG="$OUT_BASE.log"
  while out_dir; ! ( set -C; : > "$LOG" ) 2>/dev/null; do
    OUT_BASE="$base-$n"; LOG="$OUT_BASE.log"
    n=$((n + 1))
  done
  OUT="$OUT_BASE.md"
}

# Run metadata: <base>.json beside the review and its log. It holds what an
# agent (or the droid-review-ui mod) needs to tell how fresh a review is — the
# commit, branch and base it ran against, the uncommitted changes it saw, when
# it started and finished — and whether it is still going (status, pid).
#   run_meta start  <json>          before droid runs: status "running"
#   run_meta finish <json> <result> after: status ok/failed, writes the review
#                                   file from it and prints its path + session
#   run_meta status <json> <status> just the status (interrupted)
# Each write replaces the file atomically. An "interrupted" status is kept by a
# later finish: the parent of a fan-out sets it while the child may still be
# writing its own end.
run_meta() {
  ROOT="$ROOT" MODE="$MODE" SCOPE="$SCOPE" BASE="$BASE" WHAT="$WHAT" \
  MODEL="${MODEL:-}" EFFORT="${EFFORT:-}" ASK="${ASK:-}" CHECKS="${CHECKS:-}" \
  SESSION="${SESSION:-}" SESSION_FILE="${SESSION_FILE:-}" \
  OUT="${OUT:-}" LOG="${LOG:-}" PID="$$" DROID_EXIT="${DROID_EXIT:-}" HERE="$(dirname "$SELF")" \
  META_KEEP="${META_KEEP:-}" \
  SC_IDS="$(for s in $SHORTCUTS; do shortcut "$s"; done)" \
  python3 - "$@" <<'PY'
import datetime, json, os, re, subprocess, sys, zlib
mode, meta = sys.argv[1], sys.argv[2]
env = lambda k: os.environ.get(k) or None

def now():
    return datetime.datetime.now().astimezone()

def git(*args, raw=False):
    r = subprocess.run(("git",) + args, capture_output=True, text=True)
    if r.returncode != 0:
        return None
    return r.stdout if raw else r.stdout.strip()

# A run keeps a copy of its metadata outside the repo (META_KEEP), so a
# .droid-reviews deleted while droid works costs the history, not this review.
# The .json wins over the copy: after a deletion it may be only what a fan-out
# parent wrote on an interrupt, and that status must reach the child's finish.
def load():
    m = {}
    for path in (env("META_KEEP"), meta):
        try:
            with open(path) as f:
                m.update(json.load(f))
        except (OSError, TypeError, ValueError):
            pass
    return m

def save(m):
    folder = os.path.dirname(meta)
    if folder and not os.path.isdir(folder):
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, ".gitignore"), "w") as f:
            f.write("*\n")
    for path in filter(None, (meta, env("META_KEEP"))):
        tmp = "%s.%d.tmp" % (path, os.getpid())
        with open(tmp, "w") as f:
            json.dump(m, f, indent=2)
            f.write("\n")
        os.replace(tmp, path)

def ended(m, status):
    t = now()
    m["finished"] = t.isoformat(timespec="seconds")
    if m.get("started"):
        m["duration_s"] = int((t - datetime.datetime.fromisoformat(m["started"])).total_seconds())
    head = git("rev-parse", "HEAD")
    if head and m.get("head") and head != m["head"]:
        m["head_at_finish"] = head
    if m.get("status") != "interrupted":
        m["status"] = status

def worktree():
    c = {"staged": 0, "unstaged": 0, "untracked": 0}
    for line in (git("status", "--porcelain=v1", "--untracked-files=all", raw=True) or "").splitlines():
        if line.startswith("??"):
            c["untracked"] += 1
            continue
        c["staged"] += line[0] != " "
        c["unstaged"] += line[1] != " "
    return c

def worktree_files():
    """path -> content hash for each uncommitted file (None for a deleted
    one): what --compare needs to tell later whether a file the reviewer saw
    uncommitted is still as it was. None when there are too many to bother."""
    out = {}
    entries = (git("status", "--porcelain=v1", "--untracked-files=all", "-z", raw=True) or "").split("\0")
    i = 0
    while i < len(entries):
        e = entries[i]
        i += 1
        if len(e) < 4:
            continue
        out[e[3:]] = None
        if e[0] in "RC":
            i += 1   # a rename's old name follows
    if len(out) > 2000:
        return None
    paths = [f for f in out if os.path.isfile(f)]
    if paths:
        r = subprocess.run(("git", "hash-object", "--stdin-paths"), input="\n".join(paths) + "\n",
                           capture_output=True, text=True)
        hashes = r.stdout.split()
        if r.returncode == 0 and len(hashes) == len(paths):
            out.update(zip(paths, hashes))
    return out

def model_info(mid):
    """What droid lists beside the model (registry.py), {} when it lists none."""
    sys.dont_write_bytecode = True
    sys.path.insert(0, os.environ["HERE"])
    import registry
    return registry.read().get(mid) or {}

def model_name(mid):
    """What droid's /model picker calls the model ("GPT-6.1 Sol"), for people to
    read: from droid's model list, then the help's (it lags, and keeps models
    droid has retired). None when neither has it."""
    if not mid:
        return None
    name = model_info(mid).get("name")
    if name:
        return name
    try:
        out = subprocess.run(("droid", "exec", "--help"), capture_output=True, text=True, timeout=10).stdout
        hit = re.search(r"^\s+%s\s{2,}(.+?)(?: \(default\))?$" % re.escape(mid), out, re.M)
        return hit.group(1).strip() if hit else None
    except (OSError, subprocess.SubprocessError):
        return None

def model_price(mid):
    """The token-price multiplier the model costs now, as droid's /model picker
    shows it (a promotion taken off). None when droid gives none."""
    return model_info(mid).get("price") if mid else None

def model_hue(mid):
    """Which of the band's colours the model's row takes: its shortcut's place
    in SHORTCUTS, so the same model is the same colour in every run and glm,
    the first, is the band's blue; a model with no shortcut, a number from its
    id. The band takes it modulo however many colours it has."""
    if not mid:
        return None
    ids = os.environ.get("SC_IDS", "").split()
    return ids.index(mid) if mid in ids else zlib.crc32(mid.encode()) % 1000

def shortstat(*args):
    s = git("diff", "--shortstat", *args) or ""
    out = {}
    for key, word in (("files", "file"), ("insertions", "insertion"), ("deletions", "deletion")):
        m = re.search(r"(\d+) %s" % word, s)
        out[key] = int(m.group(1)) if m else 0
    return out

if mode == "start":
    m = {
        "kind": env("MODE"), "status": "running",
        "started": now().isoformat(timespec="seconds"), "finished": None,
        "pid": int(os.environ["PID"]),
        "model": env("MODEL"), "effort": env("EFFORT"),
        "droid_version": None,
        "asked": env("ASK"), "checks": env("CHECKS"),
        "continues": {"session": env("SESSION"), "review": env("SESSION_FILE")} if env("SESSION") else None,
        "round": 1,
        "repo": env("ROOT"), "branch": git("branch", "--show-current") or None,
        "head": git("rev-parse", "HEAD"), "head_subject": git("log", "-1", "--format=%s"),
        "scope": env("SCOPE"), "scope_text": env("WHAT"), "base": None,
        "uncommitted": worktree(), "uncommitted_files": worktree_files(),
        "session": None, "turns": None,
        "files": {"review": None, "log": env("LOG"), "meta": meta},
    }
    # A continuation is the next round of the review it continues: 2 for the
    # first re-check, and so on (a review from before rounds counts as 1).
    if env("SESSION"):
        prev = {}
        if env("SESSION_FILE"):
            try:
                with open(env("SESSION_FILE")[:-3] + ".json") as f:
                    prev = json.load(f)
            except (OSError, ValueError):
                pass
        m["round"] = (prev.get("round") or 1) + 1
    m["model_name"] = model_name(m["model"])
    m["price"] = model_price(m["model"])
    m["hue"] = model_hue(m["model"])
    try:
        r = subprocess.run(("droid", "--version"), capture_output=True, text=True, timeout=10)
        if r.returncode == 0:
            m["droid_version"] = r.stdout.strip() or None
    except (OSError, subprocess.TimeoutExpired):
        pass
    if m["scope"] == "none":
        pass   # the ask alone: no change to measure
    elif m["scope"] == "branch":
        base = env("BASE")
        mb = git("merge-base", base, "HEAD")
        m["base"] = {
            "ref": base, "sha": git("rev-parse", base), "merge_base": mb,
            "ahead": int(git("rev-list", "--count", base + "..HEAD") or 0),
            "behind": int(git("rev-list", "--count", "HEAD.." + base) or 0),
        }
        m["diff"] = shortstat(mb) if mb else None   # merge-base to the working tree
    else:
        m["diff"] = shortstat("HEAD")
    save(m)

elif mode == "status":
    m = load()
    # Only a run still going takes a new status: a Ctrl-C that lands after
    # the review was written must not turn its "ok" into "interrupted".
    if m.get("status", "running") != "running":
        sys.exit(0)
    m["status"] = sys.argv[3]
    ended(m, sys.argv[3])
    save(m)

elif mode == "finish":
    m, out = load(), env("OUT")
    text = open(sys.argv[3]).read().strip()
    try:
        d = json.loads(text.splitlines()[-1])
    except Exception:
        d = {"is_error": True, "result": "droid did not return JSON:\n" + text[-2000:]}
    m["session"] = d.get("session_id") or m.get("session")
    if d.get("is_error"):
        ended(m, "failed")
        m["error"] = str(d.get("result"))[:2000]
        save(m)
        prefix = "" if m["error"].startswith("droid did not") else "droid reported an error: "
        sys.stderr.write(prefix + m["error"] + "\n")
        sys.exit(1)
    rc = int(env("DROID_EXIT") or 0)
    ended(m, "ok" if rc == 0 else "failed")
    if rc != 0:
        m["error"] = "droid exited %d after reporting completion" % rc
    m["turns"] = d.get("num_turns")
    m["droid_duration_s"] = (d.get("duration_ms") or 0) // 1000
    m["files"]["review"] = out
    short = lambda sha: (sha or "?")[:7]
    lines = ["- round: %s" % m.get("round", 1),
             "- started: %s" % m.get("started"),
             "- finished: %s (%ss)" % (m["finished"], m.get("duration_s", "?")),
             "- model: %s (reasoning %s)" % (m.get("model"), m.get("effort") or "droid default"),
             "- scope: %s" % (m.get("scope_text") or "none: the ask alone")]
    where = "%s at %s" % (m.get("branch") or "detached HEAD", short(m.get("head")))
    if m.get("head_subject"):
        where += ' "%s"' % m["head_subject"]
    lines.append("- branch: %s (%s)" % (where, os.path.basename(m.get("repo") or "")))
    b = m.get("base")
    if b:
        lines.append("- base: %s at %s; merge-base %s; %d ahead, %d behind"
                     % (b["ref"], short(b["sha"]), short(b["merge_base"]), b["ahead"], b["behind"]))
    u = m.get("uncommitted") or {}
    lines.append("- uncommitted at start: %d staged, %d unstaged, %d untracked files"
                 % (u.get("staged", 0), u.get("unstaged", 0), u.get("untracked", 0)))
    df = m.get("diff")
    if df:
        lines.append("- diff reviewed: %d files, +%d -%d (tracked files; untracked not counted)"
                     % (df["files"], df["insertions"], df["deletions"]))
    if m.get("head_at_finish"):
        lines.append("- HEAD moved while it ran: %s -> %s" % (short(m.get("head")), short(m["head_at_finish"])))
    if m.get("asked"):
        lines.append("- asked: %s" % m["asked"])
    c = m.get("continues")
    if c:
        lines.append("- continues: %s" % (c.get("review") or c.get("session")))
    lines.append("- droid: %s" % (m.get("droid_version") or "?"))
    lines.append("- metadata: %s" % meta)
    lines.append("- session: %s" % m["session"])
    lines.append("- turns: %s, %ss" % (m["turns"], m["droid_duration_s"]))   # last: words() reads after it
    with open(out, "w") as f:
        title = "feedback" if m.get("kind") == "feedback" else "review"
        if (m.get("round") or 1) > 1:
            title += ", round %d" % m["round"]
        f.write("# droid %s\n\n" % title)
        f.write("\n".join(lines) + "\n\n" + (d.get("result") or "").strip() + "\n")
    save(m)
    print(out)
    print(m["session"] or "")
PY
}

# ---- Fan-out -----------------------------------------------------------------
# One child run of this script per model, in parallel, so scope, prompt, file
# naming and the result writer are the single-model path's, unchanged. Children
# run a frozen copy of the script: bash reads a script as it goes, so an edit to
# it during a long run would otherwise reach runs already in flight. Each child
# reports its log path through a file, its result on stdout, its error on
# stderr, and its exit status in <i>.rc; the parent only watches and tables.
elapsed() { printf '%dm%02ds' $(($1 / 60)) $(($1 % 60)); }
words() {  # "3.7k words" in the body, below the header's "- turns:" line
  local n; n="$(sed '1,/^- turns:/d' "$1" 2>/dev/null | wc -w | tr -d ' ')"
  if [ "$n" -ge 1000 ]; then
    printf '%d.%dk words' $((n / 1000)) $((n % 1000 / 100))
  else
    printf '%d words' "$n"
  fi
}
# bash 3.2 has no `kill -- -pgid` worth relying on here (background jobs share
# our process group), so walk the tree: droid is the child's grandchild.
kill_tree() {
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done
  kill -TERM "$1" 2>/dev/null || true
}

fan_out() {
  local i m n now line turn board="" cols=100 rc mark t
  tmpd="$(mktemp -d)"   # global: the EXIT trap outlives this function
  trap 'rm -rf "$tmpd"' EXIT
  cp "$SELF" "$tmpd/droid-review.sh"
  cp "$(dirname "$SELF")/registry.py" "$tmpd/registry.py"   # what the copy reads model prices with
  [ -t 2 ] && board=1 && cols="$(tput cols 2>/dev/null || echo 100)"

  # What every child gets besides its --model and its effort.
  local args=() effort
  [ "$SCOPE" = "branch" ] && args+=(--base "$BASE")
  [ "$MODE" = "feedback" ] && args+=(--feedback)
  [ "$SCOPE" = "uncommitted" ] && args+=(--uncommitted)
  [ -n "$CHECKS" ] && args+=(--checks "$CHECKS")
  [ -n "$ASK" ] && args+=("$ASK")

  # Per-model state, in parallel indexed arrays (bash 3.2: no associative ones).
  NAMES=() STATE=() LOGS=() RESULT=() SESS=() DUR=() INFO=() TURN=() NOTED=()
  n=0
  for m in ${MODELS//,/ }; do
    NAMES[n]="$m"; STATE[n]="run"; LOGS[n]=""; RESULT[n]=""; SESS[n]=""
    DUR[n]=0; INFO[n]="starting"; TURN[n]=0; NOTED[n]=-999
    # The model's own effort (grok:low), else the one named for all, else none.
    effort="$(entry_effort "$m")"; effort="${effort:-$EFFORT}"
    (
      rc=0
      _DROID_REVIEW_CHILD="$tmpd/$n.log" _DROID_REVIEW_STAMP="$STAMP" \
        _DROID_REVIEW_CATALOG="$CATALOG" \
        bash "$tmpd/droid-review.sh" ${args[@]+"${args[@]}"} --model "$(entry_model "$m")" ${effort:+--effort "$effort"} \
        > "$tmpd/$n.out" 2> "$tmpd/$n.err" || rc=$?
      echo "$rc" > "$tmpd/$n.rc.tmp" && mv "$tmpd/$n.rc.tmp" "$tmpd/$n.rc"
    ) &
    PIDS[n]=$!
    n=$((n + 1))
  done

  interrupted=""        # global, set from the trap
  trap 'interrupted=1' INT TERM
  local t0=$SECONDS t0_iso drawn=""
  t0_iso="$(date +%Y-%m-%dT%H:%M:%S%z)"
  say() { [ -n "$board" ] || printf '%-9s %s\n' "${NAMES[$1]}" "$2" >&2; }
  while :; do
    now=$((SECONDS - t0))
    local running=0
    for ((i = 0; i < n; i++)); do
      [ "${STATE[i]}" = "run" ] || continue
      if [ -z "${LOGS[i]}" ] && [ -s "$tmpd/$i.log" ]; then
        LOGS[i]="$(cat "$tmpd/$i.log")"
        say "$i" "started  log ${LOGS[i]}"
      fi
      if [ -f "$tmpd/$i.rc" ]; then
        rc="$(cat "$tmpd/$i.rc")"; DUR[i]=$now
        if [ "$rc" = 0 ]; then
          STATE[i]="ok"
          RESULT[i]="$(sed -n 1p "$tmpd/$i.out")"; SESS[i]="$(sed -n 2p "$tmpd/$i.out")"
          INFO[i]="$(words "${RESULT[i]}")"
          say "$i" "ok  $(elapsed "$now")  ${INFO[i]}  ${RESULT[i]}"
        else
          STATE[i]="failed"
          INFO[i]="$(grep -v '^[[:space:]]*$' "$tmpd/$i.err" | tail -1 | cut -c1-300 || true)"
          [ -n "${INFO[i]}" ] || INFO[i]="exit $rc"
          say "$i" "FAILED  $(elapsed "$now")  ${INFO[i]}"
        fi
        continue
      fi
      running=1
      # Progress is the log's last line: "[1m05s] turn 3 · Read calc.py".
      if [ -n "${LOGS[i]}" ] && line="$(tail -n 1 "${LOGS[i]}" 2>/dev/null)" && [ -n "$line" ]; then
        INFO[i]="${line#\[*\] }"
        case "${INFO[i]}" in "started "*) INFO[i]="started" ;; esac
        turn="$(printf '%s' "$line" | sed -n 's/^\[[^]]*\] turn \([0-9]*\) .*/\1/p')"
        # Without a board, a new turn is worth a line at most every 30s.
        if [ -n "$turn" ] && [ "$turn" -gt "${TURN[i]}" ]; then
          TURN[i]=$turn
          if [ $((now - NOTED[i])) -ge 30 ]; then
            NOTED[i]=$now; say "$i" "$(elapsed "$now")  ${INFO[i]}"
          fi
        fi
      fi
    done
    if [ -n "$board" ]; then
      [ -z "$drawn" ] || printf '\033[%dA' "$n" >&2
      drawn=1
      for ((i = 0; i < n; i++)); do
        case "${STATE[i]}" in
          ok) mark="✓"; t="${DUR[i]}" ;; failed|interrupted) mark="✗"; t="${DUR[i]}" ;;
          *) mark="…"; t=$now ;;
        esac
        line="$(printf '%-9s %s %6s  %s' "${NAMES[i]}" "$mark" "$(elapsed "$t")" "${INFO[i]}")"
        printf '\r\033[K%s\n' "${line:0:$((cols - 1))}" >&2
      done
    fi
    [ "$running" = 1 ] || break
    if [ -n "$interrupted" ]; then
      for ((i = 0; i < n; i++)); do
        [ "${STATE[i]}" = "run" ] || continue
        disown "${PIDS[i]}" 2>/dev/null || true   # no "Terminated" job notice
        # The status first: a child whose droid dies writes its own end at
        # once, and a finish keeps "interrupted" only if it is already there.
        [ -z "${LOGS[i]}" ] || run_meta status "${LOGS[i]%.log}.json" interrupted || true
        kill_tree "${PIDS[i]}"
        STATE[i]="interrupted"; INFO[i]="interrupted"; DUR[i]=$now
        [ -z "${LOGS[i]}" ] || log_line "${LOGS[i]}" "[$(elapsed "$now")] interrupted"
        say "$i" "interrupted  $(elapsed "$now")"
      done
      break
    fi
    # A TERM to the whole process group kills this sleep too; under set -e
    # that would end the parent before the trap above got to tidy up.
    sleep 1 || true
  done
  trap - INT TERM

  # The index: one row per model, and the machine-readable lines on stdout.
  local index="$OUT_DIR/${STAMP}-${BRANCH:-detached}-multi.md" base="$OUT_DIR/${STAMP}-${BRANCH:-detached}-multi"
  local k=2
  while out_dir; ! ( set -C; : > "$index" ) 2>/dev/null; do index="$base-$k.md"; k=$((k + 1)); done
  local ok=0 path cell
  {
    echo "# droid $([ "$MODE" = feedback ] && echo feedback || echo review), ${n} models"
    echo
    echo "- started: $t0_iso"
    echo "- finished: $(date +%Y-%m-%dT%H:%M:%S%z)"
    echo "- scope: ${WHAT:-none: the ask alone}"
    echo "- branch: ${BRANCH:-detached HEAD} at $(git rev-parse --short HEAD)"
    [ -z "$ASK" ] || echo "- asked: $ASK"
    [ -z "$EFFORT" ] || echo "- effort: $EFFORT (a model named with its own, as model:effort, ran at that)"
    echo
    echo "| model | status | time | words | session | result |"
    echo "|---|---|---|---|---|---|"
  } > "$index"
  for ((i = 0; i < n; i++)); do
    # A run that did not finish still has a session worth continuing.
    [ -n "${SESS[i]}" ] || [ -z "${LOGS[i]}" ] || \
      SESS[i]="$(sed -n 's/^\[[^]]*\] started .* session \([^ ]*\)$/\1/p' "${LOGS[i]}" 2>/dev/null | head -1 || true)"
    path="${RESULT[i]:-${LOGS[i]:--}}"
    if [ "${STATE[i]}" = "ok" ]; then
      ok=$((ok + 1)); cell="${INFO[i]% words}"
      printf '| %s | ok | %s | %s | %s | %s |\n' "${NAMES[i]}" "$(elapsed "${DUR[i]}")" \
        "$cell" "${SESS[i]:--}" "$path" >> "$index"
    else
      cell="$(printf '%s' "${INFO[i]}" | sed 's/|/\\|/g')"
      [ "$cell" = "${STATE[i]}" ] || cell="${STATE[i]}: $cell"
      printf '| %s | %s | %s | - | %s | %s |\n' "${NAMES[i]}" "$cell" \
        "$(elapsed "${DUR[i]}")" "${SESS[i]:--}" "$path" >> "$index"
      if [ "${STATE[i]}" = "${INFO[i]}" ]; then echo "${NAMES[i]} ${STATE[i]}" >&2
      else echo "${NAMES[i]} ${STATE[i]}: ${INFO[i]}" >&2; fi
    fi
    printf '%s\t%s\t%s\t%s\n' "${NAMES[i]}" "${STATE[i]}" "$path" "${SESS[i]:--}"
  done
  echo "$index"
  [ -z "$interrupted" ] || exit 130
  [ "$ok" -gt 0 ] || exit 1
  exit 0
}

[ -z "$MODELS" ] || fan_out

# How this repo proves things about itself. droid loads AGENTS.md / CLAUDE.md on
# its own, so the default is to point at it rather than keep a second copy of
# the same list in a file only this tool reads.
checks_block() {
  if [ -n "$CHECKS" ]; then
    cat "$CHECKS"
  else
    cat <<'TXT'
This repo's instructions file (AGENTS.md / CLAUDE.md, already loaded for you)
documents how it is tested and verified: read it for the commands, what each
one proves, and what it costs, and prefer the cheap ones. If it does not say,
fall back to README.md and the package manifest's scripts.
TXT
  fi
}

# Said to every run. The blocklist below enforces the deleting part; this
# keeps a reviewer from trying, and from taking the block as a reason to stop.
HANDS_OFF="Leave the working tree as you found it: do not modify tracked files, commit, or delete, move or clean up any file or folder (deleting is blocked), even ones that look stray. .droid-reviews/ holds this run's own log and must stay."

# The prompt, one sentence per array element; joined with newlines below. Shell
# has no template strings, so an array + printf is the idiomatic join.
if [ -n "$SESSION" ]; then
  if [ -n "$ASK" ]; then
    PROMPT="$ASK"
  elif [ -z "$WHAT" ]; then
    PROMPT="Look again at your earlier answer against the repo as it is now: say what still holds, what has changed, and anything new."
  else
    LINES=(
      "Re-review the current state of $WHAT."
      "For each finding or suggestion from your earlier review say whether it is"
      "now fixed, still open, or was a false positive, then list anything new in"
      "the same format, and end with the same 'Checks run' list."
    )
    PROMPT="$(printf '%s ' "${LINES[@]}")"
  fi
elif [ "$MODE" = "feedback" ]; then
  # The ask as the user put it: what droid looks at and whether it runs
  # anything is for the ask to say. Only --base / --uncommitted add the change,
  # and --checks the checks.
  LINES=()
  [ -n "$WHAT" ] && LINES+=("The change in question is $WHAT.")
  LINES+=("$ASK")
  [ -n "$CHECKS" ] && LINES+=(
    "Run the checks that bear on what you were asked, and cite them."
    "$(checks_block)"
    "End with a short 'Checks run' list naming each command and its result."
  )
  LINES+=("$HANDS_OFF")
  PROMPT="$(printf '%s\n' "${LINES[@]}")"
else
  LINES=(
    "/review Review $WHAT."
  )
  [ -n "$ASK" ] && LINES+=("The user asked you to pay particular attention to: $ASK.")
  LINES+=(
    "Do not reason off the diff alone: run the checks that cover the changed"
    "files and cite them."
    "$(checks_block)"
    "Report every finding as a markdown bullet with: severity"
    "(critical/high/medium/low), file:line, what breaks and a concrete scenario"
    "that triggers it, and why you are confident — a check you ran beats a read."
    "Only report things you have verified, not style preferences."
    "$HANDS_OFF"
    "End with a short 'Checks run' list naming each command and its result."
    "If there are no findings, say exactly 'No findings.' before that list."
  )
  PROMPT="$(printf '%s\n' "${LINES[@]}")"
fi

JSON="$(mktemp)"
META_KEEP="$JSON.meta"
trap 'rm -f "$JSON" "$JSON.rc" "$META_KEEP" "$JSON.settings"' EXIT

# Commands droid refuses outright, merged into its settings for this run only.
# `--auto medium` alone lets through any command the model itself rates low
# risk, and one rated `rm -rf .droid-reviews` "low" as cleanup. droid checks
# each part of a compound command and inside `bash -c`, and only what the
# reviewer types: a test suite that removes its own temp files still runs.
cat > "$JSON.settings" <<'SETTINGS'
{"commandBlocklist": ["rm", "rmdir", "unlink", "mv", "git rm", "git clean", "git reset", "git checkout", "git switch", "git restore", "git stash", "git commit"]}
SETTINGS

# `--auto medium` lets the reviewer build and run the test suites, which is the
# whole point; `--remove-tools` drops the file-editing tools, so it stays a
# reviewer and not an author. Which ones a run has depends on the model: GPT
# models edit with ApplyPatch, the rest (GLM, Gemini, Claude) with Edit and
# Create, so all three go. Check against your droid version, on a model of
# each kind, with
#   droid exec -m <model> --auto medium --remove-tools ApplyPatch,Edit,Create --list-tools
# — nothing under "Edit" may say allowed. droid ignores unknown flags and
# tool names silently, so a rename here fails open.
#
# `-o stream-json` emits one event per line as droid works (init, tool_call,
# tool_result, message, error, completion); progress_filter below turns those
# into the live log and leaves the final result where `-o json` would have.
DROID_ARGS=(
  exec -o stream-json -m "$MODEL"
  --auto medium --remove-tools "ApplyPatch,Edit,Create"
  --settings "$JSON.settings"
  --tag claude-triage
)
if [ -n "$EFFORT" ]; then
  DROID_ARGS+=(-r "$EFFORT")
else
  # No effort named: droid's per-model default, passed by name. Left unsaid,
  # droid takes the level in the user's own settings (sessionDefaultSettings.
  # reasoningEffort) for every model, whatever the model's default is. The run
  # still records no effort: it is the default, not a pin. Read here, after the
  # run's files are written, so the row in the band does not wait for it.
  load_catalog 2>/dev/null
  MODEL_DEFAULT="$(printf '%s\n' "$CATALOG" | awk -v m="$MODEL" '$1 == m { print $3; exit }')"
  if is_effort "${MODEL_DEFAULT:-}"; then DROID_ARGS+=(-r "$MODEL_DEFAULT"); fi
fi
[ -n "$SESSION" ] && DROID_ARGS+=(-s "$SESSION")

# Reads droid's event stream on stdin. Writes a line per event worth watching
# to the log ($1) — "[1m05s] turn 3 · Read src/app.ts" — and at the end one
# `-o json`-shaped line (result, is_error, session_id, num_turns, duration_ms)
# to $2 for the writer below. A turn is one assistant message that called tools.
# Output that is not an event (droid's own errors) is passed through as is.
progress_filter() {
  python3 -u -c '
import json, os, sys, time
log, out, model, effort = sys.argv[1:5]
t0, turn, last_msg, raw = time.time(), 0, None, []
running = {}   # commands droid started and has not had back: call id -> (turn, when)
done = err = None
session = ""
def note(text):
    # The log is for watching. A line that cannot be written (the folder was
    # deleted, the disk is full) is dropped: a crash here would close the pipe
    # and kill droid mid-review.
    s = int(time.time() - t0)
    try:
        folder = os.path.dirname(log)
        if folder and not os.path.isdir(folder):
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, ".gitignore"), "w") as f:
                f.write("*\n")
        with open(log, "a", encoding="utf-8") as f:
            f.write("[%dm%02ds] %s\n" % (s // 60, s % 60, text))
    except OSError:
        pass
def target(p):
    keys = ("file_path", "path", "pattern", "patterns", "command", "url", "query", "description", "prompt")
    for key in keys + tuple(k for k in p if k not in keys):  # then any other argument
        v = p.get(key)
        if isinstance(v, list) and v and all(isinstance(x, str) for x in v):
            v = " ".join(v)
        if isinstance(v, str) and v:
            # A path inside the repo, whatever the tool calls it (file_path,
            # directory_path, folder): relative, and the repo itself is ".".
            if key not in keys[2:] and (v + "/").startswith(os.getcwd() + "/"):
                v = v[len(os.getcwd()) + 1:] or "."
            v = " ".join(v.split())
            if key == "command":   # "cd <the repo> && x" is x: it runs there anyway
                for sep in (" && ", "; "):
                    if v.startswith("cd %s%s" % (os.getcwd(), sep)):
                        v = v[len("cd %s%s" % (os.getcwd(), sep)):]
            return v if len(v) <= 70 else v[:67] + "..."
    return ""
for line in iter(sys.stdin.readline, ""):
    try:
        e = json.loads(line)
    except ValueError:
        if line.strip():
            raw.append(line)
            note(line.strip()[:200])
        continue
    kind = e.get("type")
    if kind == "system" and e.get("subtype") == "init":
        session = e.get("session_id") or ""
        note("started %s (reasoning %s) session %s" % (e.get("model") or model, e.get("reasoning_effort") or effort or "droid default", session))
    elif kind == "tool_call":
        if e.get("messageId") != last_msg:
            turn, last_msg = turn + 1, e.get("messageId")
        name = e.get("toolName") or e.get("toolId") or "tool"
        tgt = target(e.get("parameters") or {})
        note("turn %d · %s%s" % (turn, name, " " + tgt if tgt else ""))
        if name == "Execute" and e.get("id"):
            running[e["id"]] = (turn, time.time())
    elif kind == "tool_result" and e.get("id") in running:
        # A command came back: without this line the log cannot tell a check
        # still going from droid thinking about its result.
        at, began = running.pop(e["id"])
        note("turn %d ↳ Execute %s in %ds%s" % (at, "failed" if e.get("isError") else "returned", time.time() - began,
                                                 ", %d still running" % len(running) if running else ""))
    elif kind == "error":
        err = e.get("message") or json.dumps(e)
        note("error: " + " ".join(str(err).split())[:300])
    elif kind == "completion":
        done = e
        note("done · %s turns · %ss" % (e.get("numTurns"), (e.get("durationMs") or 0) // 1000))
with open(out, "w") as f:
    if done is not None:
        f.write(json.dumps({"is_error": False, "result": done.get("finalText") or "",
                            "session_id": done.get("session_id") or session,
                            "num_turns": done.get("numTurns"),
                            "duration_ms": done.get("durationMs") or 0}) + "\n")
    elif err is not None:
        f.write(json.dumps({"is_error": True, "result": err, "session_id": session}) + "\n")
    else:
        f.write("".join(raw) or "(no output from droid)\n")
' "$@"
}

claim_log
if [ -n "${_DROID_REVIEW_CHILD:-}" ]; then
  printf '%s\n' "$LOG" > "$_DROID_REVIEW_CHILD"   # tells the fan-out parent
else
  echo "live log: $LOG" >&2
fi
META="$OUT_BASE.json"
run_meta start "$META"
# Interrupted (Ctrl-C, or TERM from a fan-out parent or a plain `kill`): stop
# droid, and say so in the log and the metadata, so nothing reads this run as
# still going. droid runs in the background and is waited on, because bash
# holds a trap until a foreground pipeline has ended: a TERM to this script
# alone used to leave droid running to its end, and then threw its review away.
# A fan-out child leaves the log line to its parent, which writes one too.
RUN=""
trap '[ -z "$RUN" ] || kill_tree "$RUN"
      [ -n "${_DROID_REVIEW_CHILD:-}" ] || log_line "$LOG" "[$(elapsed "$SECONDS")] interrupted"
      run_meta status "$META" interrupted; exit 130' INT TERM

set +e
(
  droid "${DROID_ARGS[@]}" "$PROMPT" | progress_filter "$LOG" "$JSON" "$MODEL" "$EFFORT"
  echo "${PIPESTATUS[0]}" > "$JSON.rc"
) &
RUN=$!
wait "$RUN"
STATUS="$(cat "$JSON.rc" 2>/dev/null || echo 1)"
set -e

claim_out
DROID_EXIT="$STATUS" run_meta finish "$META" "$JSON" || { rm -f "$OUT"; exit 1; }

exit "$STATUS"
}
