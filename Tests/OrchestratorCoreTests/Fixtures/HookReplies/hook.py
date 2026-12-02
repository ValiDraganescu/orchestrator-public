#!/usr/bin/env python3
# hook.py <capdir> <label> <mode> [arg]
# Captures the payload + transcript state at hook time, then replies per mode.
import sys, json, os, time
capdir, label, mode = sys.argv[1], sys.argv[2], sys.argv[3]
arg = sys.argv[4] if len(sys.argv) > 4 else ""
t0 = time.time()
raw = sys.stdin.read()
try: p = json.loads(raw)
except Exception: p = {"_raw": raw}
rec = {"label": label, "mode": mode, "t_start": t0, "payload": p, "pid": os.getpid()}
tp = p.get("transcript_path") if isinstance(p, dict) else None
def last_assistant(path):
    try:
        lines = open(path).read().splitlines()
    except Exception as e:
        return {"error": str(e)}
    out = {"lines": len(lines)}
    for l in reversed(lines):
        try: e = json.loads(l)
        except: continue
        if e.get("type") == "assistant":
            c = e.get("message", {}).get("content", [])
            txt = "".join(b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text")
            if txt:
                out["last_assistant_text"] = txt; out["ts"] = e.get("timestamp"); break
    out["last_types"] = []
    for l in lines[-4:]:
        try: e = json.loads(l); out["last_types"].append([e.get("type"), e.get("subtype"), (str(e.get("content") or e.get("attachment") or ""))[:200]])
        except: pass
    return out
if tp: rec["transcript_at_hook"] = last_assistant(tp)
os.makedirs(capdir, exist_ok=True)
n = len(os.listdir(capdir))
def save():
    rec["t_end"] = time.time()
    with open(os.path.join(capdir, f"{n:03d}-{label}.json"), "w") as f: json.dump(rec, f, indent=1)
active = p.get("stop_hook_active") or p.get("stopHookActive")
if mode == "block-once":
    save()
    if active: sys.exit(0)
    print(json.dumps({"decision": "block", "reason": arg or "SPIKE-STOP: Before you stop, quote this sentence word for word: the zebra codeword is ZEBRA-42."}))
elif mode == "ctx-json":
    save(); print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": arg or "SPIKE-CTX: the secret codeword is MANGO-17."}}))
elif mode == "ctx-plain":
    save(); print(arg or "SPIKE-PLAIN: the secret codeword is KIWI-88.")
elif mode == "sleep-silent":
    time.sleep(float(arg or 5)); save()
elif mode == "badjson":
    save(); print('{"decision": "block", "reason": "BAD-JSON-REASON"')  # truncated JSON
elif mode == "sleep-block":
    time.sleep(float(arg or 10)); save()
    if not active: print(json.dumps({"decision":"block","reason":"LATE-BLOCK: quote LATE-99."}))
elif mode == "raw-once":
    save()
    if not active: print(open(arg).read().strip())
elif mode == "capture":
    save()
