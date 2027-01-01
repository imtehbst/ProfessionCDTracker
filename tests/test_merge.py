# Self-check for tools/merge_accounts.py on a fake WTF folder (never touches the real one).
# Run: python tests/test_merge.py
import os, sys, tempfile
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
import merge_accounts as m

A = '''
ProfessionCDTrackerDB = {
["ignore"] = {
},
["ids"] = {
["Mooncloth"] = 18560,
["Dedicated Study"] = 1225469,
},
["pinned"] = true,
["angle"] = -116.3127301825254,
["mine"] = {
["Sy"] = true,
},
["chars"] = {
["Sy"] = {
["Mooncloth"] = 1796355356,
["Dedicated Study"] = 1796098218,
},
["Pal"] = {
["Transmute: Arcanite"] = 1796000000,
},
},
}
'''
B = '''
ProfessionCDTrackerDB = {
["chars"] = {
["Hunter"] = {
["Salt Shaker"] = 1796100000,
},
["Pal"] = {
["Transmute: Arcanite"] = 1796500000,
},
["Gone"] = {
["Mooncloth"] = 1,
},
},
["ids"] = {
["Mooncloth"] = 18560,
},
["angle"] = 165.3017626800073,
["pinned"] = true,
["mine"] = {
["Hunter"] = true,
},
["ignore"] = {
["Gone"] = true,
},
}
'''

with tempfile.TemporaryDirectory() as wtf:
    paths = []
    for acct, text in (("ACCT1", A), ("206269#1", B)):
        d = os.path.join(wtf, "Account", acct, "SavedVariables"); os.makedirs(d)
        p = os.path.join(d, "ProfessionCDTracker.lua"); open(p, "w").write(text); paths.append(p)

    # refuses while WoW is running
    m.wow_running = lambda: True
    m.run(wtf, log=lambda *_: None)
    assert open(paths[0]).read() == A

    m.run(wtf, check_wow=False, log=lambda *_: None)
    a, b = (m.parse(open(p).read()) for p in paths)
    for db in (a, b):
        assert db["chars"]["Sy"] == {"Mooncloth": 1796355356, "Dedicated Study": 1796098218}
        assert db["chars"]["Hunter"] == {"Salt Shaker": 1796100000}
        assert db["chars"]["Pal"]["Transmute: Arcanite"] == 1796500000  # newest wins
        assert "Gone" not in db["chars"]  # forgotten on one account stays forgotten
        assert db["mine"] == {"Sy": True, "Hunter": True}
        assert db["ids"]["Dedicated Study"] == 1225469
    assert a["angle"] == -116.3127301825254 and b["angle"] == 165.3017626800073  # per-account settings kept
    assert os.path.exists(paths[0] + ".bak")

    # second run changes nothing
    before = [open(p).read() for p in paths]
    m.run(wtf, check_wow=False, log=lambda *_: None)
    assert before == [open(p).read() for p in paths]

    # the written file is valid Lua that gives the same table (if lupa is installed)
    try:
        import lupa
        L = lupa.LuaRuntime()
        L.execute(open(paths[1]).read())
        assert L.eval('ProfessionCDTrackerDB.chars.Sy.Mooncloth') == 1796355356
        assert L.eval('ProfessionCDTrackerDB.angle') == 165.3017626800073
    except ImportError:
        pass

# cleared on one account: the other's old copy stays gone, a newer use comes back, merging again changes nothing
KEY = "Mag;Mooncloth"
def acct(ready=None, gone=None):
    return {"chars": {"Mag": {"Mooncloth": ready} if ready else {}}, "gone": {KEY: gone} if gone else {}, "mine": {"Mag": True}}
for order in (1, -1):
    got = m.merge([acct(gone=500000), acct(ready=500000)][::order])
    assert got["chars"] == {"Mag": {}} and got["gone"] == {KEY: 500000}, got
    assert m.merge([got, got]) == got
    got = m.merge([acct(gone=500000), acct(ready=800000)][::order])
    assert got["chars"] == {"Mag": {"Mooncloth": 800000}} and got["gone"] == {}, got
# a clear the addon heard from the guild (goneByX) stays one on both, unless either account cleared the row by hand
def heard(t): return dict(acct(gone=t), goneByX={KEY: t})
for order in (1, -1):
    assert m.merge([heard(500000), acct(ready=500000)][::order])["goneByX"] == {KEY: 500000}
    for t in (400000, 500000, 600000):  # B's clear by hand: earlier, at the same time, later
        got = m.merge([heard(500000), acct(gone=t)][::order])
        assert got["goneByX"] == {} and got["gone"] == {KEY: max(t, 500000)}, got
assert m.merge([{"chars": {}}, {}])["gone"] == {}  # saves from before clears were remembered

print("merge_accounts self-check: all passed")
