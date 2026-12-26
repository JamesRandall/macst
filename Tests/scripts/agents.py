#!/usr/bin/env python3
"""Drives macst-mcp as an agent and an editor would, and checks the answers.

  Tests/scripts/agents.py mcp|dap  SERVER  IMAGE [--attach]

IMAGE is a program with a label called Wave, such as resources/programs/Rasters.s.
"""
import base64, json, subprocess, sys, threading, queue

mode, server, image = sys.argv[1:4]
attach = "--attach" in sys.argv
p = subprocess.Popen([server] + (["--dap"] if mode == "dap" else []) + (["--attach"] if attach else []), stdin=subprocess.PIPE, stdout=subprocess.PIPE)
failed = 0
threading.Timer(60, lambda: (print("FAIL  took too long", flush=True), p.kill(), __import__('os')._exit(1))).start()

def check(what, ok, detail=""):
    global failed
    failed += not ok
    print(("pass  " if ok else "FAIL  ") + what + (f"  ({str(detail)[:150]})" if detail != "" else ""), flush=True)

def finish():
    p.stdin.close()
    try: p.wait(5)
    except subprocess.TimeoutExpired: check("it ends", False); p.kill()
    import os; os._exit(1 if failed else 0)

if mode == "mcp":
    n = 0
    def rpc(method, **params):
        global n
        n += 1
        p.stdin.write((json.dumps({"jsonrpc": "2.0", "id": n, "method": method, "params": params}) + "\n").encode()); p.stdin.flush()
        return json.loads(p.stdout.readline())["result"]
    def tool(name, **a):
        r = rpc("tools/call", name=name, arguments=a)
        text = "\n".join(c.get("text", "") for c in r["content"])
        return r.get("isError", False), text, [c for c in r["content"] if c["type"] == "image"]
    rpc("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "test", "version": "1"})
    check("lists tools", len(rpc("tools/list")["tools"]) > 40)
    err, t, _ = tool("open", path=image); check("opens a program", not err, t.split("\n")[0])
    err, t, _ = tool("run", seconds=12); check("runs", not err, t.split("\n")[0])
    err, t, im = tool("screenshot"); check("takes a screenshot", not err and im and base64.b64decode(im[0]["data"])[:4] == b"\x89PNG", t)
    err, t, _ = tool("press_keys", keys=["SPACE", "joy fire"], seconds=0.2, after=0.5); check("presses a key", not err, t.split("\n")[0])
    err, t, _ = tool("registers"); check("registers", not err and "a7=" in t)
    err, t, _ = tool("keep"); check("keeps a snapshot", not err)
    err, t, _ = tool("add_breakpoint", kind="write", address="$FF8240"); check("adds a breakpoint", not err, t.split("\n")[0])
    err, t, _ = tool("run", seconds=1); check("stops there", "written" in t.lower() or "COLOR0" in t, t.split("\n")[0])
    err, t, _ = tool("step_back"); check("steps back", not err, t.split("\n")[0])
    err, t, _ = tool("delete_breakpoint", all=True); check("deletes it", not err)
    err, t, _ = tool("restore"); check("restores", not err)
    err, t, _ = tool("write_memory", address="$7F000", text="HELLO"); err2, t, _ = tool("read_memory", address="$7F000", length=8)
    check("writes and reads memory", not err and not err2 and "48 45 4C 4C 4F" in t.upper() or "48454C4C4F" in t.upper(), t[:60])
    err, t, _ = tool("evaluate", expression="nonsense("); check("mistakes are errors", err, t)
    err, t, _ = tool("find_symbols", text="wav"); check("finds symbols", "Wave" in t, t[:80])
    err, t, _ = tool("hardware"); check("the hardware", "timers" in t)
    if attach: err, t, _ = tool("continue"); check("goes on in the window", not err, t.split("\n")[0])
    finish()

events, replies = queue.Queue(), queue.Queue()
sys.excepthook = lambda k, e, t: (print(f"FAIL  line {t.tb_lineno}: {k.__name__} {e}", flush=True), p.kill(), __import__('os')._exit(1))
def reader():
    while True:
        length = 0
        while True:
            l = p.stdout.readline()
            if not l: return
            if l == b"\r\n": break
            if l.lower().startswith(b"content-length:"): length = int(l.split(b":")[1])
        m = json.loads(p.stdout.read(length))
        (events if m["type"] == "event" else replies).put(m)
threading.Thread(target=reader, daemon=True).start()
seq = 0
def ask(command, **a):
    global seq
    seq += 1
    b = json.dumps({"seq": seq, "type": "request", "command": command, "arguments": a}).encode()
    p.stdin.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); p.stdin.flush()
    r = replies.get(timeout=20)
    if not r["success"]: check(command, False, r.get("message"))
    return r.get("body", {})
def event(name, timeout=30):
    while True:
        e = events.get(timeout=timeout)
        if e["event"] == name: return e.get("body", {})
def top():
    f = ask("stackTrace", threadId=1)["stackFrames"][0]
    return f["name"], f.get("source", {}).get("name"), f["line"], f["instructionPointerReference"]

check("initialises", ask("initialize", adapterID="macst").get("supportsStepBack"))
event("initialized")
ask("launch", program=image, stopOnEntry=True)
ask("setExceptionBreakpoints", filters=[])
b = ask("setFunctionBreakpoints", breakpoints=[{"name": "Wave"}])["breakpoints"][0]; check("a breakpoint on a label", b["verified"], b)
ask("configurationDone")
check("stops on entry", event("stopped")["reason"] == "entry", top())
ask("continue", threadId=1)
s = event("stopped"); t = top(); check("stops at it", s["reason"] == "breakpoint" and t[0].startswith("Wave"), t)
check("knows the source line", t[1] is not None and t[2] > 0, t)
ask("setFunctionBreakpoints", breakpoints=[])
before = top()
ask("next", threadId=1); event("stopped"); t = top(); check("next goes to another line", t[2] != before[2], (before, t))
if t[1]:
    src = ask("stackTrace", threadId=1)["stackFrames"][0]["source"]["path"]
    r = ask("setBreakpoints", source={"path": src}, breakpoints=[{"line": t[2]}])["breakpoints"][0]; check("a breakpoint on a line", r["verified"], r)
ask("stepIn", threadId=1, granularity="instruction"); event("stopped"); x = top()
ask("stepBack", threadId=1); event("stopped"); check("steps back", top()[3] == t[3], (x[3], top()[3]))
v = ask("variables", variablesReference=1)["variables"]; check("registers", len(v) == 17 and v[0]["name"] == "d0", len(v))
check("evaluates", ask("evaluate", expression="a7 + 4")["result"].startswith("$"))
d = ask("disassemble", memoryReference=t[3], instructionCount=8)["instructions"]; check("disassembles", len(d) == 8, d[0]["instruction"])
m = ask("readMemory", memoryReference=t[3], count=16); check("reads memory", len(base64.b64decode(m["data"])) == 16)
ask("setBreakpoints", source={"path": "x"}, breakpoints=[])
ask("continue", threadId=1)
import time; time.sleep(1)
ask("pause", threadId=1); check("pauses", event("stopped")["reason"] in ("pause", "breakpoint"))
ask("disconnect")
finish()
