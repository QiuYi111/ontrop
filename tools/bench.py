#!/usr/bin/env python3
"""Small, dependency-free benchmark for the release binary.

Measures:
  * cold start: `ontrop --version` (process + image load), median of 30
  * REPL start: spawn -> first prompt visible (pty), median of 5
  * idle RSS: REPL sitting at the prompt
  * one-turn RSS: peak sampled during a mock turn

Run from the repo root:  python3 tools/bench.py
"""
import os, pty, select, statistics, subprocess, sys, time, json

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "build", "ontrop-arm64")
if not os.path.exists(BIN):
    BIN = os.path.join(ROOT, "build", "ontrop")
SCRIPT = os.path.join(ROOT, "examples", "mock-hello.janet")
PROMPT = "\u276f".encode()

def cold(n=30):
    ts = []
    for _ in range(n):
        t = time.perf_counter()
        subprocess.run([BIN, "--version"], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, check=True)
        ts.append((time.perf_counter() - t) * 1000)
    return {"median_ms": round(statistics.median(ts), 2),
            "min_ms": round(min(ts), 2), "max_ms": round(max(ts), 2)}

def spawn():
    env = {k: v for k, v in os.environ.items() if k != "NO_COLOR"}
    env["TERM"] = "xterm-256color"
    m, s = pty.openpty()
    p = subprocess.Popen([BIN, "--provider", "mock", "--script", SCRIPT],
                         stdin=s, stdout=s, stderr=s, close_fds=True,
                         cwd=ROOT, env=env)
    os.close(s)
    return p, m

def read_until_prompt(m, deadline):
    buf = b""
    while time.time() < deadline:
        r, _, _ = select.select([m], [], [], 0.05)
        if r:
            try: buf += os.read(m, 65536)
            except OSError: break
            if PROMPT in buf: return buf
    return buf

def drain(m, sec):
    end = time.time() + sec
    while time.time() < end:
        r, _, _ = select.select([m], [], [], 0.03)
        if r:
            try: os.read(m, 65536)
            except OSError: break

def rss(pid):
    out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)]).strip()
    return int(out) * 1024

def repl_start(n=5):
    ts, rss_idle = [], []
    for _ in range(n):
        p, m = spawn()
        t = time.perf_counter()
        read_until_prompt(m, time.time() + 5)
        ts.append((time.perf_counter() - t) * 1000)
        drain(m, 0.2)
        rss_idle.append(rss(p.pid))
        os.write(m, b"/quit\r")
        drain(m, 0.3)
        try: p.wait(timeout=3)
        except subprocess.TimeoutExpired: p.kill()
    return {"median_ms": round(statistics.median(ts), 2),
            "idle_rss_bytes": int(statistics.median(rss_idle))}

def turn_rss():
    p, m = spawn()
    read_until_prompt(m, time.time() + 5)
    drain(m, 0.2)
    idle = rss(p.pid)
    os.write(m, b"hi\r")
    peak = idle
    deadline = time.time() + 3
    while time.time() < deadline:
        peak = max(peak, rss(p.pid))
        drain(m, 0.03)
    drain(m, 0.3)
    os.write(m, b"/quit\r")
    drain(m, 0.3)
    try: p.wait(timeout=3)
    except subprocess.TimeoutExpired: p.kill()
    return {"idle_bytes": idle, "peak_bytes": peak}

if __name__ == "__main__":
    if not os.path.exists(BIN):
        sys.exit("build/ontrop not found; run make build")
    out = {"binary": BIN, "bytes": os.path.getsize(BIN),
           "cold": cold(), "repl": repl_start(), "turn": turn_rss()}
    print(json.dumps(out, indent=2))
