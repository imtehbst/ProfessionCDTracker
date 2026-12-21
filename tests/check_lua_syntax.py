# Syntax check for every .lua file in the repo, as WoW reads it (Lua 5.1). No game or CI needed.
# Run: python tests/check_lua_syntax.py .
# Uses luac -p (Lua 5.1) when it is installed; otherwise lupa (pip install lupa) compiles each file.
import os, shutil, subprocess, sys

root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
files = []
for dp, dn, fn in os.walk(root):
    dn[:] = [d for d in dn if not d.startswith(".")]
    files += [os.path.join(dp, f) for f in fn if f.endswith(".lua")]
if not files:
    sys.exit("no .lua files under " + root)

luac = shutil.which("luac")
bad = []
if luac:
    for f in sorted(files):
        r = subprocess.run([luac, "-p", f], capture_output=True, text=True)
        if r.returncode != 0:
            bad.append((f, (r.stderr or r.stdout).strip()))
else:
    import lupa
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    compile_ = lua.execute("return function(src, name) local f, e = load(src, name); return f ~= nil, e end")
    for f in sorted(files):
        ok, err = compile_(open(f, encoding="utf-8").read(), "@" + f)
        if not ok:
            bad.append((f, str(err)))

for f, msg in bad:
    print("SYNTAX ERROR", os.path.relpath(f, root), msg)
if bad:
    sys.exit(1)
print("Lua syntax: %d files OK (%s)" % (len(files), "luac 5.1" if luac else "lupa"))
