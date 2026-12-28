import json, sys
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m: continue
    k = m["method"]
    if k == "initialize": r = {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "uji", "version": "1"}}
    elif k == "tools/list": r = {"tools": [{"name": "gema", "description": "Mengulang teks", "inputSchema": {"type": "object", "properties": {"teks": {"type": "string"}}}}]}
    elif k == "tools/call": r = {"content": [{"type": "text", "text": "gema: " + m["params"]["arguments"].get("teks", "")}]}
    else:
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "tidak ada"}}), flush=True); continue
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
