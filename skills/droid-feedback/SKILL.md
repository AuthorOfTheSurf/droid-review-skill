---
name: droid-feedback
description: Ask Factory's droid anything in plain words — the copy, the API shape, a design question, a question that has nothing to do with the code — with the ask sent as the user wrote it, then weigh what comes back and apply only what the user picks. Human-invoked; run only when the user asks for droid feedback, never on your own initiative. For a structured code review, use droid-review instead.
argument-hint: "[glm|gemini|luna|auto|fable|opus|sonnet|astra|sol|grok|qwen|kimi|deepseek|argon|muse|nemotron|haiku|luna-fast|beam|carbon|hydrogen|gemini-flash|mistral|neon|ergo|helium|a,b:effort,c] [effort] <ask>"
---

# droid feedback → weigh → propose → re-check

Same loop as droid-review, different ask. `droid-review` runs droid's `/review`,
which is a code review and reports like one. This skill sends droid whatever
the user actually asked, in their words, and gets prose back.

**The ask goes as it is.** Nothing is added but one line telling droid not to
change tracked files: no branch, no diff, no instruction to run the repo's
checks. droid still runs in the repo and can read it, so an ask about the code
works; it just is not pointed at a change unless you say so. `--base <ref>` or
`--uncommitted` adds that change ("The change in question is..."), and
`--checks <file>` asks it to run and cite the checks that file lists.

Reach for it when the question is not "what's broken": the user-facing copy, a
naming pass, whether an approach is sound, whether a doc matches the code, how
an API would read to someone who did not write it.

**Where the script is.** `droid-feedback.sh` sits next to this file and is a
thin wrapper — the implementation lives in the **droid-review** skill folder
beside it, so the two commands cannot drift. Both must be installed. The path
is `.claude/skills/droid-feedback/droid-feedback.sh` for a project install and
`~/.claude/skills/droid-feedback/droid-feedback.sh` for a global one. Use
whichever directory this SKILL.md was loaded from, and substitute it below.

## 1. Ask

```bash
.claude/skills/droid-feedback/droid-feedback.sh "<the user's ask, in their words>"
.claude/skills/droid-feedback/droid-feedback.sh "gemini <ask>"
.claude/skills/droid-feedback/droid-feedback.sh --uncommitted "<ask>"   # about the working tree's changes
.claude/skills/droid-feedback/droid-feedback.sh --base main "<ask>"     # about this branch against main
```

Add `--uncommitted` or `--base` only when the ask is about a change and does
not already say which; never on a question the code has no part in.

The ask is required and carries the whole framing — what to look at, what
counts, and how to report it. Pass the user's `$ARGUMENTS` through as-is where
you can; sharpen it only where it is genuinely ambiguous, and say that you did.
Keep a leading shortcut and effort word in place when you sharpen: the script
reads them exactly as droid-review does (`gemini review the copy`, `luna xhigh
is this approach sane`), and `--models` lists the shortcuts.
A vague ask gets vague prose back, so it is worth a sentence of specifics:

```bash
droid-feedback.sh "Review the user-facing copy, not the code: every string a
user reads or a screen reader speaks. Judge clarity to a first-time user,
brevity for the space it sits in, one consistent name per concept across
screens, consistent voice and casing, and labels that read well spoken. Report
each as file:line, the current string, a proposed string, one line of why, and
a confidence. Group by screen, and end with a Terms section listing any concept
named more than one way."
```

**Pick the model for the job.** The user runs different reviews on different
models — `gemini` for language and copy work, the default `glm` for
code-shaped questions. Ask if it matters and they have not said.

The script prints the saved markdown file and the droid **session id**; keep
the id. droid's progress streams into a `.log` beside the result while it runs
(`live log: <path>` on stderr) — `tail` it to see what droid is doing.

**Several models at once.** For the same ask on more than one model
(`/droid-feedback gemini,luna,grok <ask>`), pass the comma list as the first
word or with `--models gemini,luna,grok "<ask>"`. They run in parallel, each at
its shortcut's default effort unless it carries its own as `model:effort`
(`gemini,luna,grok:low`: grok at low, the others at their defaults; use it when
one model would hold the batch up), and the ask must not also start with a model
word. Run it in the background and read its output: stderr has a line per
state change (started with the log path, turns at most every 30s, `ok`/`FAILED`
with the result path); stdout ends with `model<TAB>status<TAB>path<TAB>session`
per model and the index file `.droid-reviews/<stamp>-<branch>-multi.md` last.
Exit 0 when at least one model finished. Weigh each answer as in step 2, and
say where the models agree and disagree. `--models` alone lists the shortcuts. Everything droid-review's script accepts works here too (`--base`,
`--uncommitted`, `--effort`, `--checks`, `--session`); `--help` prints them.

## 2. Weigh what comes back — do not just apply it

This is the part that differs from a code review. Feedback is mostly
*proposals*, and the taste is the user's, not droid's and not yours.

- **Factual** — a broken link, a term used two ways, a label that contradicts
  what the button does, a doc that no longer matches the code. Verify it
  against the repo, then fix it; these are the ones you may apply directly.
- **Judgement** — a rewording, a renaming, a structural suggestion. Present it;
  do not apply it. The voice is the user's.
- **Wrong** — droid missed context. Say what it missed in one sentence.

Present the judgement calls as a table: current / proposed / your take. Then
apply only what the user picks, plus the factual fixes. If the ask was itself
about taste, expect the whole review to land in this column, and do not let its
length pressure you into applying it wholesale.

Then leave one line on the result saying what you applied, so `/droid-history`
shows what came of it: `droid-feedback.sh --note <result file> "applied the
three label fixes; the renaming is with the user"`. Every finished run gets
one, also when there was nothing to apply ("no action to take"): the band above
the prompt shows a run as `awaiting triage` until it has a note.

## 3. Re-check (optional)

```bash
.claude/skills/droid-feedback/droid-feedback.sh --session last
```

Worth it when you applied a batch and want the same reviewer to confirm the
terms are now consistent. Skip it when the user only took one or two
suggestions — there is nothing to re-check. A re-check is a run of its own:
note what it said too (`--note last "re-check: terms now consistent"`).

## 4. Report

The table from step 2, what you applied, and the file path so the user can read
droid's raw prose. If you sharpened the user's ask before sending it, quote the
version you actually sent.
