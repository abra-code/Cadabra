# aichat.bench.py
# Benchmark engine + result store for the model picker's Benchmark section.
#
#   run    - benchmark one model (GGUF via the bundled llama-server, MLX via mlx-agent
#            bench), append the record to the JSON store, print the display text.
#   lookup - print the display text for a model from the store (no benchmarking).
#
# Records are keyed by the model's display label and stamped with machine info
# (hw.model, chip, RAM), so the store stays meaningful if it ever travels between
# Macs. Display shows this machine's latest record first, then other machines'.
#
# Invoked by aichat.select.local.model.benchmark.sh with the bundle's embedded
# python3; stdlib only. Display text goes to stdout (markdown with two-space hard
# breaks, matching the info pane); diagnostics go to stderr.
import argparse
import datetime
import json
import os
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.request

HEALTH_TIMEOUT_S = 600
COMPLETION_TIMEOUT_S = 1800

# Generation is measured on ordinary prose, not on the filler that measures prefill: a model
# continuing "The quick brown fox..." repeats it, and MTP (multi-token prediction) then has every
# drafted token accepted, which overstated its speed-up about twofold (Qwen4-35B-A3B: 100% of
# drafts accepted and 45 tok/s on the filler, 71% and 36 tok/s on this prompt, 29 tok/s without
# MTP on both). Without MTP the speed does not depend on the text.
GEN_PROMPT = ("Explain in a few paragraphs how a refrigerator keeps food cold, "
              "for a curious ten-year-old.")


def file_tail(path, lines=3):
    try:
        with open(path) as f:
            return " | ".join(f.read().strip().splitlines()[-lines:])
    except OSError:
        return ""


def sysctl(name):
    try:
        return subprocess.check_output(["/usr/sbin/sysctl", "-n", name], text=True).strip()
    except Exception:
        return ""


def machine_info():
    ram_gb = 0
    try:
        ram_gb = int(sysctl("hw.memsize")) // (1024 ** 3)
    except ValueError:
        pass
    return {"model": sysctl("hw.model"), "chip": sysctl("machdep.cpu.brand_string"), "ram_gb": ram_gb}


def load_db(path):
    try:
        with open(path) as f:
            db = json.load(f)
        if isinstance(db, dict) and isinstance(db.get("records"), list):
            return db
    except (OSError, ValueError):
        pass
    return {"version": 1, "records": []}


def save_db(path, db):
    # mkstemp (unique name), not a fixed .tmp: two picker windows finishing concurrent
    # benchmarks must never interleave writes into the same temp file.
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".benchmarks-")
    with os.fdopen(fd, "w") as f:
        json.dump(db, f, indent=1)
    os.replace(tmp, path)


def http_json(url, payload=None, timeout=COMPLETION_TIMEOUT_S):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.load(resp)


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def bench_gguf(args):
    port = free_port()
    base = f"http://127.0.0.1:{port}"
    # Policy args go BEFORE our -c so llama-server's last-wins parsing keeps the bench
    # context small even when the policy carries its own --ctx-size (CPU-fallback path).
    cmd = [args.llama_server, "--model", args.model]
    cmd += (args.server_args or "").split()
    # One argument each, so a helper file's path keeps its spaces (--shard FILE, the drafter's
    # options): given as --server-arg=VALUE, since a value starting with "--" is not taken otherwise.
    cmd += args.server_arg
    cmd += ["-c", str(args.prompt_tokens + args.gen_tokens + 512),
            "--host", "127.0.0.1", "--port", str(port), "--no-webui"]
    print("launching:", " ".join(cmd), file=sys.stderr)
    # Server stderr goes to a file: a PIPE fills at ~64 KB during long loads (the server
    # logs every health poll) and deadlocks the very models most worth benchmarking.
    logfd, logpath = tempfile.mkstemp(prefix="aichat_bench_srv_", suffix=".log")
    # A load that copies the model rather than mapping it ("--load-mode none", from
    # llama_copy_load_args in aichat.server.library.sh) takes longer.
    copies = any(a == "--load-mode" and b == "none" for a, b in zip(cmd, cmd[1:]))
    health_timeout = HEALTH_TIMEOUT_S * (2 if copies else 1)
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=logfd)
    os.close(logfd)
    try:
        deadline = time.time() + health_timeout
        while time.time() < deadline:
            try:
                if http_json(f"{base}/health", timeout=5).get("status") == "ok":
                    break
            except Exception:
                pass
            if proc.poll() is not None:
                raise RuntimeError("llama-server exited during startup: " + file_tail(logpath))
            time.sleep(1)
        else:
            raise RuntimeError("llama-server did not become healthy in time")

        filler = "The quick brown fox jumps over the lazy dog. " * (args.prompt_tokens // 2)
        toks = http_json(f"{base}/tokenize", {"content": filler})["tokens"]
        if len(toks) < args.prompt_tokens:
            raise RuntimeError("filler prompt too short")
        prompt_ids = toks[:args.prompt_tokens]

        def one_run(prompt, n_predict):
            # ignore_eos: a model that ends its answer early would be timed on fewer tokens.
            r = http_json(f"{base}/completion", {
                "prompt": prompt, "n_predict": n_predict, "ignore_eos": True,
                "temperature": 0, "cache_prompt": False, "stream": False,
            })
            if "error" in r:
                raise RuntimeError(f"completion error: {r['error']}")
            return r["timings"]

        one_run(prompt_ids[:32], 8)  # cheap warm-up: page weights in, warm the GPU
        prefills, gens, ttfts = [], [], []
        drafted = accepted = 0
        for _ in range(args.runs):
            t = one_run(prompt_ids, 1)
            prefills.append(t["prompt_per_second"])
            ttfts.append(t["prompt_ms"] / 1000.0)
            t = one_run(GEN_PROMPT, args.gen_tokens)
            gens.append(t["predicted_per_second"])
            # Present only when the server drafts (MTP or a DFlash drafter); how often the drafts
            # were right is what decides the speed-up, so it is shown with the result.
            drafted += t.get("draft_n", 0)
            accepted += t.get("draft_n_accepted", 0)
        result = {
            "prefill_tps": round(statistics.median(prefills), 1),
            "gen_tps": round(statistics.median(gens), 1),
            "ttft_s": round(statistics.median(ttfts), 2),
        }
        if drafted:
            result["draft_acceptance"] = round(accepted / drafted, 2)
        return result
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except Exception:
            proc.kill()
            proc.wait()
        try:
            os.unlink(logpath)
        except OSError:
            pass


def bench_mlx(args):
    cmd = [args.mlx_agent, "bench", "--model", args.model,
           "--prompt-tokens", str(args.prompt_tokens),
           "--gen-tokens", str(args.gen_tokens), "--runs", str(args.runs)]
    print("launching:", " ".join(cmd), file=sys.stderr)
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=3600)
    for line in proc.stdout.splitlines():
        if line.startswith("RESULT_JSON:"):
            r = json.loads(line[len("RESULT_JSON:"):])
            return {
                "prefill_tps": round(float(r["prefill_tps"]), 1),
                "gen_tps": round(float(r["gen_tps"]), 1),
                "ttft_s": round(float(r["ttft_s"]), 2),
            }
    err = (proc.stderr or "").strip().splitlines()
    raise RuntimeError("mlx-agent bench produced no RESULT_JSON: " + " | ".join(err[-3:]))


def machine_label(m):
    ram = f", {m['ram_gb']} GB" if m.get("ram_gb") else ""
    return f"{m.get('chip') or m.get('model') or 'unknown Mac'}{ram}"


def same_machine(a, b):
    # hw.model alone merges differently-specced units of the same Mac model; RAM splits them.
    return a.get("model") == b.get("model") and a.get("ram_gb") == b.get("ram_gb")


def speculative_mode(r):
    # "on" (measured with MTP or with a DFlash drafter), "off" (a model that has one, measured
    # without it) or "none". Records from before the mtp field existed were measured with MTP
    # exactly when their note said so.
    if "on" in (r.get("mtp"), r.get("drafter")):
        return "on"
    if "off" in (r.get("mtp"), r.get("drafter")):
        return "off"
    return "on" if "MTP" in r.get("note", "") else "none"


def record_note(r):
    parts = [r["note"]] if r.get("note") else []
    acc = r.get("draft_acceptance")
    for key, name in (("drafter", "DFlash drafter"), ("mtp", "MTP")):
        if r.get(key) == "on":
            parts.append(f"{name} on, {acc:.0%} of drafted tokens accepted" if acc is not None else f"{name} on")
        elif r.get(key) == "off":
            parts.append(f"{name} off")
    return "; ".join(parts)


def format_records(db, label, model_path, this_machine):
    # label + path: two files with the same basename (LM Studio vs HF cache copies) must
    # not share a history. Records from other machines have foreign paths, so the path
    # match applies only to this machine's rows.
    matches = [r for r in db["records"] if r["label"] == label]
    mine = [r for r in matches if same_machine(r["machine"], this_machine)
            and (not model_path or r.get("model_path") == model_path)]
    others = [r for r in matches if not same_machine(r["machine"], this_machine)]
    if not mine and not others:
        return ""
    br = "  "
    lines = []
    # This machine's latest with speculative decoding (MTP or a drafter) and latest without,
    # newest first, so the two can be compared.
    with_drafts = [r for r in mine if speculative_mode(r) == "on"]
    without = [r for r in mine if speculative_mode(r) != "on"]
    mine_shown = sorted(with_drafts[-1:] + without[-1:], key=lambda r: r["date"], reverse=True)
    for r in mine_shown + others[-1:]:
        note = record_note(r)
        note = f" · {note}" if note else ""
        lines.append(f"**{machine_label(r['machine'])}** ({r['engine'].upper()}){note}" + br)
        lines.append(f"Prefill: {r['prefill_tps']:g} tok/s · Generate: {r['gen_tps']:g} tok/s · First token: {r['ttft_s']:g} s" + br)
        lines.append(f"{r['prompt_tokens']}-token prompt, {r['gen_tokens']} generated, median of {r['runs']} · {r['date'][:10]}" + br)
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["run", "lookup"])
    ap.add_argument("--db", required=True)
    ap.add_argument("--label", required=True)
    ap.add_argument("--engine", choices=["gguf", "mlx"])
    ap.add_argument("--model")
    ap.add_argument("--llama-server")
    ap.add_argument("--mlx-agent")
    ap.add_argument("--server-args", default="", help="llama-server options without spaces in them, split at spaces")
    ap.add_argument("--server-arg", action="append", default=[],
                    help="one llama-server argument, kept whole (a path); repeat for each")
    ap.add_argument("--prompt-tokens", type=int, default=2048)
    ap.add_argument("--gen-tokens", type=int, default=128)
    ap.add_argument("--runs", type=int, default=2)
    ap.add_argument("--note", default="", help="annotation stored with the record, e.g. 'GPU busy - CPU fallback'")
    ap.add_argument("--mtp", choices=["none", "on", "off"], default="none",
                    help="whether a model with an MTP head was measured with it (on) or without (off)")
    ap.add_argument("--drafter", choices=["none", "on", "off"], default="none",
                    help="whether a model with a linked DFlash drafter was measured with it (on) or without (off)")
    args = ap.parse_args()

    this_machine = machine_info()

    if args.mode == "lookup":
        print(format_records(load_db(args.db), args.label, args.model or "", this_machine))
        return 0

    if not args.model or not args.engine:
        print("run mode needs --engine and --model", file=sys.stderr)
        return 2
    result = bench_gguf(args) if args.engine == "gguf" else bench_mlx(args)
    record = {
        "label": args.label, "engine": args.engine, "model_path": args.model,
        "machine": this_machine,
        "prompt_tokens": args.prompt_tokens, "gen_tokens": args.gen_tokens, "runs": args.runs,
        "date": datetime.datetime.now().isoformat(timespec="seconds"),
    }
    if args.note:
        record["note"] = args.note
    if args.mtp != "none":
        record["mtp"] = args.mtp
    if args.drafter != "none":
        record["drafter"] = args.drafter
    record.update(result)
    # Load only now: the bench ran for minutes, and another window may have persisted its
    # own record meanwhile - a read-modify-write spanning the bench would discard it.
    db = load_db(args.db)
    db["records"].append(record)
    save_db(args.db, db)
    print(format_records(db, args.label, args.model, this_machine))
    return 0


def _terminated(signum, frame):
    # Default SIGTERM handling would skip the finally: blocks and orphan the bench
    # llama-server on the GPU (app quit sends TERM). SystemExit runs them.
    raise SystemExit(143)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, _terminated)
    signal.signal(signal.SIGHUP, _terminated)
    sys.exit(main())
