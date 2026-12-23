"""Runs searches inside the app through the WebView's debugging port, because
`adb shell input text` cannot type Arabic. Prints the found file names of each
query, one line per query. Usage: search.py <pid> <query>..."""
import json
import subprocess
import sys
import urllib.request

import websocket

subprocess.run(
    ["adb", "forward", "tcp:9334", f"localabstract:webview_devtools_remote_{sys.argv[1]}"],
    check=True, stdout=subprocess.DEVNULL,
)
pages = json.load(urllib.request.urlopen("http://127.0.0.1:9334/json", timeout=10))
page = next(p for p in pages if p["type"] == "page")
ws = websocket.create_connection(page["webSocketDebuggerUrl"], suppress_origin=True, timeout=30)
for n, query in enumerate(sys.argv[2:], 1):
    js = (
        "window.__TAURI_INTERNALS__.invoke('search', {query: %s})"
        ".then(r => r.results.map(x => x.path.split('/').pop()).join(', '))" % json.dumps(query)
    )
    ws.send(json.dumps({"id": n, "method": "Runtime.evaluate",
                        "params": {"expression": js, "awaitPromise": True, "returnByValue": True}}))
    while True:
        reply = json.loads(ws.recv())
        if reply.get("id") == n:
            break
    result = reply["result"]
    print(result["result"].get("value", "") if "exceptionDetails" not in result
          else "ERROR " + json.dumps(result["exceptionDetails"])[:300])
