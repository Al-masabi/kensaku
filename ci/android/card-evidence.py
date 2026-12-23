"""Prints what the web page and Chromium's own accessibility tree say about the
result card, through the WebView's debugging port. Usage: card-evidence.py <pid>"""
import json
import subprocess
import sys
import urllib.request

import websocket

subprocess.run(
    ["adb", "forward", "tcp:9333", f"localabstract:webview_devtools_remote_{sys.argv[1]}"],
    check=True, stdout=subprocess.DEVNULL,
)
pages = json.load(urllib.request.urlopen("http://127.0.0.1:9333/json", timeout=10))
page = next(p for p in pages if p["type"] == "page")
ws = websocket.create_connection(page["webSocketDebuggerUrl"], suppress_origin=True, timeout=15)
ids = iter(range(1, 100))


def call(method, **params):
    n = next(ids)
    ws.send(json.dumps({"id": n, "method": method, "params": params}))
    while True:
        reply = json.loads(ws.recv())
        if reply.get("id") == n:
            return reply["result"]


JS = """(() => {
  const c = document.querySelector('[data-index="0"] > *');
  if (!c) return 'no card in the page';
  const r = c.getBoundingClientRect(), s = getComputedStyle(c);
  const hit = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
  return JSON.stringify({tag: c.tagName, x: r.x, y: r.y, w: r.width, h: r.height,
    visibility: s.visibility, opacity: s.opacity, tapHitsCard: c.contains(hit),
    text: c.innerText.slice(0, 120)});
})()"""
print("page:", call("Runtime.evaluate", expression=JS, returnByValue=True)["result"].get("value"))
tree = call("Accessibility.getFullAXTree")["nodes"]
cards = [
    n for n in tree
    if n.get("role", {}).get("value") in ("button", "row")
    and "\u0646\u0633\u062e\u0629" in str(n.get("name", {}).get("value"))
]
print("engine accessibility tree:", len(tree), "nodes;", len(cards), "card(s)")
for n in cards:
    print(" ", n["role"]["value"], "ignored =", n["ignored"], "name =", n["name"]["value"][:120])
