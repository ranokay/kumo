#!/usr/bin/env python3 -I
# PROTOTYPE helper: drives a background Finder window through cua-driver's accessibility tree, in one named
# session so element tokens stay valid between calls.
#   finder.py open <path>                 opens a Finder window there and prints its window id
#   finder.py search <window id> <text>   types into the window's search field and prints the result rows
#   finder.py rows <window id>            prints the window's rows and status text
#   finder.py close <window id>
import json, subprocess, sys, time

SESSION = "fpoff"
FINDER = "com.apple.finder"


def call(tool, args):
    args = {**args, "session": SESSION}
    out = subprocess.run(["cua-driver", "call", tool, json.dumps(args)], capture_output=True, text=True).stdout
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        sys.exit(f"{tool}: {out[:500]}")


def finder_pid():
    apps = call("list_apps", {})
    for a in apps.get("apps", apps if isinstance(apps, list) else []):
        if a.get("bundle_id") == FINDER:
            return a["pid"]
    sys.exit("Finder not running")


def state(pid, wid):
    return call("get_window_state", {"pid": pid, "window_id": wid})


def find(st, role, label=None):
    for e in st["elements"]:
        if e.get("role") == role and (label is None or e.get("label") == label):
            return e
    return None


def toolbar_field(st):
    # The search field Finder shows in the toolbar once its Search button is pressed.
    top = st["window_bounds"]["y"]
    for e in st["elements"]:
        f = e.get("frame")
        if e.get("role") == "AXTextField" and f and top <= f["y"] < top + 52:
            return e
    return None


def rows(st):
    # Item names in the window's list, plus the static texts that describe a search (scope bar, counts).
    names = [e.get("value") or e.get("label") for e in st["elements"] if e.get("role") == "AXTextField"
             and e.get("frame") and e["frame"]["y"] >= st["window_bounds"]["y"] + 52]
    texts = [e.get("value") or e.get("label") for e in st["elements"]
             if e.get("role") in ("AXStaticText", "AXRadioButton", "AXButton") and e.get("frame")]
    return names, texts


def main():
    cmd = sys.argv[1]
    if cmd == "open":
        r = call("launch_app", {"bundle_id": FINDER, "urls": ["file://" + sys.argv[2].rstrip("/") + "/"]})
        for w in r.get("windows", []):
            print(w["window_id"], w["title"])
        return
    pid, wid = finder_pid(), int(sys.argv[2])
    if cmd == "search":
        st = state(pid, wid)
        field = toolbar_field(st)
        if field is None:
            button = find(st, "AXButton", "Search")
            call("click", {"pid": pid, "window_id": wid, "element_token": button["element_token"]})
            time.sleep(0.5)
            st = state(pid, wid)
            field = toolbar_field(st)
        print(json.dumps(call("type_text", {"pid": pid, "window_id": wid, "element_token": field["element_token"],
                                           "text": sys.argv[3]}))[:300])
        time.sleep(float(sys.argv[4]) if len(sys.argv) > 4 else 6)
        cmd = "rows"
    if cmd == "rows":
        st = state(pid, wid)
        names, texts = rows(st)
        print("title:", st.get("window_title"))
        print("rows:", names)
        print("texts:", [t for t in texts if t][:40])
    elif cmd == "close":
        call("press_key", {"pid": pid, "window_id": wid, "key": "w", "modifiers": ["cmd"]})


main()
