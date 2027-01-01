"""Share ProfessionCDTracker cooldowns between your WoW accounts on this PC.

WoW keeps addon data per account, so a character on one account can't see the
other account's cooldowns. This copies them across: every account's saved file
ends up with all your characters (newest end time wins). WoW only reads these
files when it starts, and rewrites them when you log out, so this never writes
while Wow.exe is running.

Usage: pythonw merge_accounts.py ["D:\\World of Warcraft\\_forever_\\WTF"]
"""
import glob, os, re, subprocess, sys

DEFAULT_WTF = r"D:\World of Warcraft\_forever_\WTF"
VAR = "ProfessionCDTrackerDB"


# --- tiny reader/writer for WoW's SavedVariables format (tables, strings, numbers, booleans)
def parse(src):
    pos = 0
    tok = re.compile(r'\s*(?:--[^\n]*\s*)*')

    def skip():
        nonlocal pos
        pos = tok.match(src, pos).end()

    def value():
        nonlocal pos
        skip()
        c = src[pos]
        if c == "{":
            pos += 1
            t, n = {}, 1
            while True:
                skip()
                if src[pos] == "}":
                    pos += 1
                    return t
                if src[pos] == "[":
                    pos += 1
                    k = value()
                    skip(); assert src[pos] == "]", pos; pos += 1
                    skip(); assert src[pos] == "=", pos; pos += 1
                    t[k] = value()
                else:
                    t[n] = value(); n += 1
                skip()
                if src[pos] in ",;":
                    pos += 1
        if c == '"':
            m = re.compile(r'"((?:[^"\\]|\\.)*)"', re.S).match(src, pos)
            pos = m.end()
            return re.sub(r'\\(.)', lambda e: {"n": "\n", "t": "\t"}.get(e.group(1), e.group(1)), m.group(1))
        m = re.compile(r'-?(?:\d+\.?\d*(?:[eE][-+]?\d+)?|0x[0-9a-fA-F]+)|true|false|nil').match(src, pos)
        assert m, "can't read value at %d" % pos
        pos = m.end()
        w = m.group(0)
        if w in ("true", "false"): return w == "true"
        if w == "nil": return None
        if w.startswith(("0x", "-0x")): return int(w, 16)
        f = float(w)
        return int(f) if f.is_integer() and "." not in w and "e" not in w.lower() else f

    m = re.compile(r'\s*' + VAR + r'\s*=').search(src)
    if not m:
        return None
    pos = m.end()
    return value()


def dump(v, indent=""):
    if isinstance(v, dict):
        if not v:
            return "{\n" + indent + "}"
        inner = indent + "\t"
        rows = []
        for k in sorted(v, key=lambda k: (isinstance(k, str), k)):
            key = '["%s"]' % k.replace("\\", "\\\\").replace('"', '\\"') if isinstance(k, str) else "[%d]" % k
            rows.append(inner + key + " = " + dump(v[k], inner) + ",")
        return "{\n" + "\n".join(rows) + "\n" + indent + "}"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, str):
        return '"%s"' % v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    if isinstance(v, float) and v.is_integer():
        return str(int(v))
    return repr(v)


def wow_running():
    try:
        out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq Wow.exe", "/NH"], capture_output=True, text=True,
                             creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0)).stdout
        return "Wow.exe" in out
    except OSError:
        return True  # can't tell: don't risk writing


def merge(dbs):
    """dbs: list of saved tables (one per account). Returns the merged shared parts."""
    chars, mine, ignore, ids, gone = {}, set(), set(), {}, {}
    hand = set()  # cleared by hand on any account: the addon then ignores even the owner's old message
    for db in dbs:
        for char, cds in (db.get("chars") or {}).items():
            into = chars.setdefault(char, {})
            for name, ready in (cds or {}).items():
                into[name] = max(into.get(name, 0), ready)
        mine |= {c for c, on in (db.get("mine") or {}).items() if on}
        ignore |= {c for c, on in (db.get("ignore") or {}).items() if on}
        ids.update(db.get("ids") or {})
        for key, t in (db.get("gone") or {}).items():
            gone[key] = max(gone.get(key, 0), t)
            if (db.get("goneByX") or {}).get(key) != t:
                hand.add(key)
    # Cleared on one account: the other's old copy must not bring it back, only a newer use
    # (an hour or more later, the same slack the addon uses for your own characters).
    # shortcut: a cooldown cleared by hand while it still ran goes too; that character's next login reads it again.
    for key, t in list(gone.items()):
        char, _, name = key.partition(";")
        ready = chars.get(char, {}).get(name)
        if ready is None:
            continue
        if ready > t + 3600:
            del gone[key]
        else:
            del chars[char][name]
    # shortcut: a character you forget on one account comes back if it's yours on another; forget it on both.
    ignore -= mine
    for c in ignore:
        chars.pop(c, None)
    return {"chars": chars, "mine": {c: True for c in mine}, "ignore": {c: True for c in ignore}, "ids": ids, "gone": gone,
            "goneByX": {k: t for k, t in gone.items() if k not in hand}}


def run(wtf, check_wow=True, log=print):
    files = [f for f in glob.glob(os.path.join(wtf, "Account", "*", "SavedVariables", "ProfessionCDTracker.lua"))]
    if len(files) < 2:
        log("Only %d account(s) have ProfessionCDTracker data; nothing to share." % len(files))
        return 0
    if check_wow and wow_running():
        log("WoW is running; try again after you quit the game.")
        return 0
    dbs = []
    for f in files:
        with open(f, encoding="utf-8") as h:
            db = parse(h.read())
        if not isinstance(db, dict):
            log("Skipping %s: couldn't read it." % f)
            return 1
        dbs.append(db)
    shared = merge(dbs)
    changed = 0
    for f, db in zip(files, dbs):
        new = dict(db)
        new.update(shared)  # per-account settings (window/button position, pinned) stay as they were
        if new == db:
            continue
        text = "\n" + VAR + " = " + dump(new) + "\n"
        if parse(text) != new:  # never write something we can't read back (an if, not assert: python -O skips asserts)
            raise ValueError("merged data for %s didn't read back the same; nothing written" % f)
        bak = f + ".bak"
        if os.path.exists(bak):
            os.remove(bak)
        os.replace(f, bak)
        with open(f, "w", encoding="utf-8", newline="\n") as h:
            h.write(text)
        changed += 1
        log("Updated " + f)
    log("Shared %d character(s) across %d accounts; %d file(s) changed." % (len(shared["chars"]), len(files), changed))
    return 0


if __name__ == "__main__":
    sys.exit(run(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_WTF))
