"""What droid says about its models, asked of droid itself: `droid.list_models`
over JSON-RPC, the list its /model picker shows. Each model comes with its
reasoning levels and default, its display name, the token-price multiplier it
costs now (a promotion already taken off), a promotion's label, the "new"
badge and a deprecation date. It takes about two seconds, so the answer is
kept for an hour in the temp folder, per droid binary; the listings (--efforts,
--whats-new) always ask again.

droid's bundle was readable JavaScript until 1.36 and this file used to read
the registry out of the binary, with the model families, the fallback of a
deprecated model and the end date of a badge or a promotion. droid's own
answer has none of those three.

models-since.txt, beside this file, is this skill's own record: the droid
version each model was first seen on (see its header).

droid-review.sh reads all of it: the catalog, --efforts and --whats-new, and
the name and price a run records in its .json."""

import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import time

REQUEST = {"jsonrpc": "2.0", "factoryApiVersion": "1.0.0", "type": "request", "id": "1",
           "method": "droid.list_models", "params": {"includeDisabled": True}}
TTL_S = 3600
_memo = None


def _cache_path():
    exe = shutil.which("droid")
    try:
        real = os.path.realpath(exe)
        st = os.stat(real)
    except (OSError, TypeError):
        return None
    key = hashlib.sha1(("%s %d %d" % (real, st.st_mtime_ns, st.st_size)).encode()).hexdigest()[:12]
    folder = os.environ.get("DROID_REVIEW_CACHE_DIR") or tempfile.gettempdir()
    return os.path.join(folder, "droid-review-models-%d-%s.json" % (os.getuid(), key))


def models(fresh=False):
    """droid's models as it lists them, one dict each; [] when droid gives none.
    `fresh` asks droid whatever is kept."""
    global _memo
    if _memo is not None and not fresh:
        return _memo
    path = _cache_path()
    if path and not fresh:
        try:
            st = os.stat(path)
            if st.st_uid == os.getuid() and 0 <= time.time() - st.st_mtime < TTL_S:
                with open(path, encoding="utf-8") as f:
                    kept = json.load(f)
                if isinstance(kept, list) and kept:
                    _memo = kept
                    return kept
        except (OSError, ValueError):
            pass
    found = []
    try:
        out = subprocess.run(("droid", "exec", "--input-format", "stream-jsonrpc", "-o", "stream-jsonrpc"),
                             input=json.dumps(REQUEST) + "\n", capture_output=True, text=True,
                             encoding="utf-8", errors="replace", timeout=30).stdout
        for line in out.splitlines():
            try:
                msg = json.loads(line)
            except ValueError:
                continue
            if isinstance(msg, dict) and msg.get("id") == "1" and isinstance(msg.get("result"), dict):
                found = [m for m in msg["result"].get("models") or [] if isinstance(m, dict) and m.get("id")]
    except (OSError, subprocess.SubprocessError):
        pass
    if found and path:
        try:
            fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".droid-review-models-")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(found, f)
            os.replace(tmp, path)
        except OSError:
            pass
    if found:
        _memo = found
    return found


def levels(m):
    """(levels, default) as the catalog prints them: "-" for a model with no
    reasoning setting, "?" when droid gives no levels."""
    lv = [str(x) for x in m.get("supportedReasoningEfforts") or []]
    if not lv:
        return "?", "-"
    if lv == ["none"]:
        return "-", "-"
    return ",".join(lv), str(m.get("defaultReasoningEffort") or "-")


def read(fresh=False):
    """{model id: {name, price, promo, new, dep, disabled}}: what the picker shows beside it."""
    info = {}
    for m in models(fresh):
        price = m.get("tokenMultiplier")
        info[m["id"]] = {
            "name": m.get("displayName"),
            "price": price if isinstance(price, (int, float)) and not isinstance(price, bool) else None,
            "promo": m.get("promoLabel") or None,
            "new": (m.get("newBadgeLabel") or "new") if m.get("isNew") else None,
            "dep": (m.get("deprecationDate") or "yes") if m.get("deprecated") else None,
            "disabled": bool(m.get("disabled")),
        }
    return info


def price(i):
    """The multiplier a model costs now; None when droid gives none."""
    return i.get("price") if i else None


def since():
    """{model id: the droid version it was first recorded on, "-" for before the record began}."""
    out = {}
    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "models-since.txt"), encoding="utf-8") as f:
            for line in f:
                parts = line.split("#")[0].split()
                if len(parts) == 2:
                    out.setdefault(parts[0], parts[1])
    except OSError:
        pass
    return out


def version_key(v):
    """A droid or model version ("1.36.0", "4-5") as something that sorts."""
    return tuple(int(n) for n in re.findall(r"\d+", v))


def name_and_version(mid):
    """("gpt-", "-astra"), (6, 2) for gpt-6.2-astra: the id around its first
    version number, and that number. Two ids with the same name are versions of
    one model. None for an id with no number."""
    m = re.match(r"(.*?)(\d+(?:[.-]\d+)*)(.*)$", mid)
    return ((m.group(1), m.group(3)), version_key(m.group(2))) if m else None


def newer_versions(mid, ids):
    """The ids in `ids` that are a higher version of `mid`, highest first."""
    mine = name_and_version(mid)
    if not mine:
        return []
    hits = [(nv[1], i) for i in ids if i != mid and (nv := name_and_version(i)) and nv[0] == mine[0] and nv[1] > mine[1]]
    return [i for _, i in sorted(hits, reverse=True)]
