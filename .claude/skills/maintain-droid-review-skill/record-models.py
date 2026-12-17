#!/usr/bin/env python3
"""Add the models droid lists now, and models-since.txt does not, to
models-since.txt under the installed droid version. Run by the maintain pass,
logged in (logged out, droid lists fewer models). Prints what it added.
Custom models and models droid lists as disabled are left out."""

import os
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
skill = os.path.join(here, "..", "..", "..", "skills", "droid-review")
sys.dont_write_bytecode = True
sys.path.insert(0, skill)
import registry  # noqa: E402

version = subprocess.run(("droid", "--version"), capture_output=True, text=True).stdout.strip()
models = registry.models(fresh=True)
if not version or not models:
    sys.exit("could not read droid's version or its model list")
known = registry.since()
new = [m["id"] for m in models if m["id"] not in known and not m.get("isCustom") and not m.get("disabled")]
if new:
    with open(os.path.join(skill, "models-since.txt"), "a", encoding="utf-8") as f:
        f.writelines("%s %s\n" % (mid, version) for mid in new)
print("droid %s: %s" % (version, ", ".join(new) if new else "no new models"))
