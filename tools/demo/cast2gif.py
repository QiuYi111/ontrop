#!/usr/bin/env python3
"""
tools/demo/cast2gif.py -- Trim long API wait / thinking spinner stretches from an
asciicast-v2 recording while keeping real typing, real streaming, and real tool output
authentic, then render to GIF via `agg`.

Usage:
  python3 tools/demo/cast2gif.py docs/side.cast docs/demo-evolve.gif
"""
import argparse
import json
import os
import re
import subprocess
import sys

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
SPINNER_RE = re.compile(r"(thinking\s*·|[⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\s+(thinking|working))")


def strip_ansi(s: str) -> str:
    return ANSI_RE.sub("", s)


def is_spinner_frame(data: str) -> bool:
    plain = strip_ansi(data)
    return "\r" in data and bool(SPINNER_RE.search(plain))


def trim_cast(in_path: str, out_cast: str, max_idle: float, max_think: float, speed: float):
    with open(in_path, "r", encoding="utf-8") as f:
        lines = [l for l in f if l.strip()]

    header = json.loads(lines[0])
    events = [json.loads(l) for l in lines[1:]]

    # Pass 1: collapse long contiguous thinking-spinner bursts (> max_think sec)
    # Keep the first 60% and last 40% of max_think so token counts genuinely climb.
    filtered = []
    i = 0
    n = len(events)
    while i < n:
        ev = events[i]
        if ev[1] == "o" and is_spinner_frame(ev[2]):
            j = i
            while j < n and events[j][1] == "o" and is_spinner_frame(events[j][2]):
                j += 1
            burst = events[i:j]
            span = burst[-1][0] - burst[0][0]
            if span > max_think and len(burst) > 8:
                head_t = burst[0][0] + max_think * 0.65
                tail_t = burst[-1][0] - max_think * 0.35
                kept = [e for e in burst if e[0] <= head_t or e[0] >= tail_t]
                filtered.extend(kept)
            else:
                filtered.extend(burst)
            i = j
        else:
            filtered.append(ev)
            i += 1

    # Pass 2: cap idle gaps and apply optional playback speed
    out_events = []
    out_t = 0.0
    prev_t = filtered[0][0] if filtered else 0.0
    for ts, kind, data in filtered:
        dt = max(0.0, ts - prev_t)
        prev_t = ts
        if dt > max_idle:
            dt = max_idle
        out_t += dt / speed
        out_events.append([round(out_t, 4), kind, data])

    with open(out_cast, "w", encoding="utf-8") as f:
        f.write(json.dumps(header, ensure_ascii=False) + "\n")
        for ev in out_events:
            f.write(json.dumps(ev, ensure_ascii=False) + "\n")

    raw_dur = (events[-1][0] - events[0][0]) if len(events) >= 2 else 0.0
    new_dur = out_events[-1][0] if out_events else 0.0
    return raw_dur, new_dur, header


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("input_cast")
    ap.add_argument("output_gif")
    ap.add_argument("--max-idle", type=float, default=1.1, help="Cap single idle gap (s)")
    ap.add_argument("--max-think", type=float, default=1.6, help="Cap continuous thinking spinner burst (s)")
    ap.add_argument("--speed", type=float, default=1.15, help="Gentle playback speed multiplier")
    ap.add_argument("--font-size", type=int, default=18, help="agg font size (px)")
    ap.add_argument("--theme", default="monokai", help="agg theme")
    args = ap.parse_args()

    trimmed = os.path.splitext(args.input_cast)[0] + ".trimmed.cast"
    raw_dur, new_dur, header = trim_cast(
        args.input_cast, trimmed, args.max_idle, args.max_think, args.speed
    )
    print(f"trimmed cast: {raw_dur:.1f}s -> {new_dur:.1f}s ({trimmed})")

    cmd = [
        "agg",
        "--font-size", str(args.font_size),
        "--theme", args.theme,
        "--line-height", "1.35",
        trimmed,
        args.output_gif,
    ]
    subprocess.run(cmd, check=True)
    size = os.path.getsize(args.output_gif)
    print(f"rendered {args.output_gif} ({size / 1024:.0f} KB)")


if __name__ == "__main__":
    main()
