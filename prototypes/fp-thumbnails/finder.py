#!/usr/bin/env python3 -I
# PROTOTYPE helper: drives one background Finder window through cua-driver's accessibility tree, in one named
# session so element tokens stay valid between calls. The window id comes from the first argument.
#   finder.py <wid> shot <png>           screenshot of the window, prints its title
#   finder.py <wid> view <icon|list|column|gallery>
#   finder.py <wid> open <name>          opens a folder or file shown in the window
#   finder.py <wid> select <name>        selects an item
#   finder.py <wid> back
#   finder.py <wid> rows                 item names in the window
#   finder.py <wid> find <text>          elements whose label or value contains text
import json, os, subprocess, sys, time

SESSION = os.environ.get("CUA_SESSION", "thumbs1")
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
        if a.get("bundle_id") == FINDER and a.get("pid"):
            return a["pid"]
    sys.exit("Finder not running")


def state(pid, wid, shot=False):
    return call("get_window_state", {"pid": pid, "window_id": wid, "include_screenshot": shot})


def items(st):
    # File names in the content area: text fields (list, column) or images and text (icon, gallery).
    left = st.get("window_bounds", {}).get("x", 0) + 200  # past the sidebar
    out = []
    for e in st["elements"]:
        f = e.get("frame")
        if not f or f["x"] < left or e.get("role") not in ("AXTextField", "AXStaticText", "AXImage", "AXCell"):
            continue
        name = e.get("value") or e.get("label")
        if name:
            out.append((name, e))
    return out


def find_item(st, name):
    for n, e in items(st):
        if n == name and "AXOpen" in (e.get("actions") or []):
            return e
    for n, e in items(st):
        if n == name:
            return e
    sys.exit(f"no item named {name!r}")


def main():
    wid, cmd = int(sys.argv[1]), sys.argv[2]
    pid = finder_pid()
    if cmd == "shot":
        r = call("get_window_state", {"pid": pid, "window_id": wid, "include_accessibility_tree": False,
                                      "screenshot_out_file": os.path.abspath(sys.argv[3])})
        print(r.get("window_title"), sys.argv[3])
    elif cmd == "view":
        st = state(pid, wid)
        e = next(e for e in st["elements"] if e.get("role") == "AXRadioButton" and e.get("label") == f"{sys.argv[3]} view")
        print(call("click", {"pid": pid, "window_id": wid, "element_token": e["element_token"]}).get("summary"))
    elif cmd in ("open", "select"):
        st = state(pid, wid)
        e = find_item(st, sys.argv[3])
        tool = "double_click" if cmd == "open" else "click"
        r = call(tool, {"pid": pid, "window_id": wid, "element_token": e["element_token"]})
        print(r.get("summary") or r)
        time.sleep(1.5)
        print("title:", state(pid, wid).get("window_title"))
    elif cmd == "back":
        st = state(pid, wid)
        e = next(e for e in st["elements"] if e.get("role") == "AXButton" and e.get("label") == "back")
        print(call("click", {"pid": pid, "window_id": wid, "element_token": e["element_token"]}).get("summary"))
    elif cmd == "rows":
        st = state(pid, wid)
        print("title:", st.get("window_title"))
        print([n for n, _ in items(st)])
    elif cmd == "find":
        st = state(pid, wid)
        for e in st["elements"]:
            s = f"{e.get('label')} {e.get('value')}"
            if sys.argv[3].lower() in s.lower():
                print(e.get("element_index"), e.get("role"), repr(e.get("label")), repr(e.get("value"))[:60], e.get("actions"), e.get("frame"))


main()
