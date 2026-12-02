#!/usr/bin/env python3
"""The full test suite, fast: the same tests as `swift test`, run by several
xctest processes at once.

`swift test` runs 2000+ tests in one process, one after the other. This
runner lists the same tests (`swift test list`), groups them by class, and
gives the groups to WORKERS xctest processes at a time. Every test listed
must run, or the run fails.

  scripts/test-fast.py [--workers N] [--filter REGEX] [--timeout SECONDS]

Build first (`swift build --build-tests`); `make gate` does.

How the work is split:
- A unit is one test class, run in its own process (tests of a class keep
  running one after the other, as under `swift test`).
- A class that took more than SPLIT_OVER seconds last time is split into one
  unit per test, so no single class sets the wall clock.
- Classes that took almost nothing are batched into one process.
- Longest first. Durations come from the last run (.build/test-fast/
  timings.json); without them every class is one unit, a little slower.

Isolation: each worker has its own Application Support namespace
(`OrchestratorCoreTests-wNN`), so two processes never share state.json,
sockets or files there. A test must not use any other fixed path, port or
keychain item: see the knowledge document `fast-gate`.
"""
import argparse, json, os, re, subprocess, sys, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPLIT_OVER = 4.0      # seconds: a slower class runs one test per process
BATCH_UNDER = 0.3     # seconds: quicker classes share a process...
BATCH_TOTAL = 1.5     # ...up to this much expected time
CASE = re.compile(r"^Test Case '-\[(\S+)\.(\S+) (\S+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)")
ERROR = re.compile(r"^.*: error: -\[.*$")


def sh(args):
    return subprocess.run(args, cwd=ROOT, capture_output=True, text=True)


def list_tests(bundle, json_path):
    """Every test in the bundle as Target.Class/test, from SwiftPM's own
    lister (what `swift test list` runs), else from `swift test list`."""
    helper = os.path.join(os.path.dirname(sh(["xcrun", "--find", "swift-build"]).stdout.strip()),
                          "..", "libexec", "swift", "pm", "swiftpm-xctest-helper")
    if os.path.exists(helper):
        if os.path.exists(json_path):
            os.remove(json_path)
        sh([helper, bundle, json_path])
        try:
            tests = []

            def walk(node, parent):
                if "tests" in node:
                    for child in node["tests"]:
                        walk(child, node.get("name", ""))
                else:
                    tests.append("%s/%s" % (parent, node["name"]))
            walk(json.load(open(json_path)), "")
            if tests:
                return tests
        except Exception:
            pass
    listed = sh(["swift", "test", "list", "--skip-build"])
    return [l.strip() for l in listed.stdout.splitlines() if re.match(r"^\w+\.\w+/\w+$", l.strip())]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workers", type=int, default=os.cpu_count() or 8)
    ap.add_argument("--filter", default=None, help="regex over Target.Class/test")
    ap.add_argument("--timeout", type=float, default=300, help="per process, seconds")
    args = ap.parse_args()
    started = time.time()
    out_dir = os.path.join(ROOT, ".build", "test-fast")

    # Swift Testing tests don't run under the xctest tool: refuse to skip them silently.
    hit = sh(["grep", "-rlE", r"^\s*import Testing\b", "Tests"]).stdout.strip()
    if hit:
        sys.exit("test-fast: Swift Testing tests found; this runner runs XCTest only:\n" + hit)

    # No SwiftPM here: `swift test list` waits for the build lock, minutes
    # when another `swift test` runs in this checkout.
    bin_path = os.path.join(ROOT, ".build", "debug")
    bundles = [f for f in os.listdir(bin_path) if f.endswith(".xctest")] if os.path.isdir(bin_path) else []
    if len(bundles) != 1:
        sys.exit("test-fast: no test bundle in %s; run `swift build --build-tests` first" % bin_path)
    bundle = os.path.join(bin_path, bundles[0])
    xctest = sh(["xcrun", "--find", "xctest"]).stdout.strip()

    os.makedirs(out_dir, exist_ok=True)
    tests = list_tests(bundle, os.path.join(out_dir, "tests.json"))
    if args.filter:
        tests = [t for t in tests if re.search(args.filter, t)]
    if not tests:
        sys.exit("test-fast: no tests listed")

    log_dir = os.path.join(out_dir, "logs")
    os.makedirs(log_dir, exist_ok=True)
    for f in os.listdir(log_dir):
        os.remove(os.path.join(log_dir, f))
    timings_path = os.path.join(out_dir, "timings.json")
    try:
        known = json.load(open(timings_path))
    except Exception:
        known = {}

    # Units: (expected seconds, [xctest specs], [tests]).
    classes = {}
    for t in tests:
        classes.setdefault(t.split("/")[0], []).append(t)
    units, small = [], []
    for cls, members in classes.items():
        times = [known.get(t) for t in members]
        total = sum(x for x in times if x is not None)
        if total > SPLIT_OVER:
            for t, x in zip(members, times):
                units.append((x if x is not None else 0.5, [t], [t]))
        elif known and all(x is not None for x in times) and total < BATCH_UNDER:
            small.append((total, cls, members))
        else:
            units.append((total if total else 1.0, [cls], members))
    batch, batch_total = [], 0.0
    for total, cls, members in sorted(small):
        batch.append((cls, members)); batch_total += total
        if batch_total >= BATCH_TOTAL:
            units.append((batch_total, [c for c, _ in batch], [t for _, m in batch for t in m]))
            batch, batch_total = [], 0.0
    if batch:
        units.append((batch_total, [c for c, _ in batch], [t for _, m in batch for t in m]))
    units.sort(key=lambda u: -u[0])

    lock = threading.Lock()
    queue = list(enumerate(units))
    results = {}   # test -> (status, seconds)
    problems = []  # text blocks to print

    def worker(slot):
        env = dict(os.environ)
        env["ORCHESTRATOR_APP_SUPPORT_NAMESPACE"] = "OrchestratorCoreTests-w%02d" % slot
        while True:
            with lock:
                if not queue:
                    return
                index, (_, specs, members) = queue.pop(0)
            log = os.path.join(log_dir, "%04d.log" % index)
            timed_out = False
            with open(log, "w") as out:
                proc = subprocess.Popen([xctest, "-XCTest", ",".join(specs), bundle], cwd=ROOT, env=env,
                                        stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                                        start_new_session=True)
                try:
                    proc.wait(timeout=args.timeout)
                except subprocess.TimeoutExpired:
                    timed_out = True
                    try:
                        os.killpg(proc.pid, 9)
                    except OSError:
                        proc.kill()
                    proc.wait()
            seen, errors = {}, []
            for line in open(log, errors="replace"):
                m = CASE.match(line)
                if m:
                    seen["%s.%s/%s" % (m.group(1), m.group(2), m.group(3))] = (m.group(4), float(m.group(5)))
                elif ERROR.match(line):
                    errors.append(line.rstrip())
            with lock:
                results.update(seen)
                missing = [t for t in members if t not in seen]
                failed = [t for t, (s, _) in seen.items() if s == "failed"]
                if failed or errors:
                    problems.append("\n".join(errors + ["  failed: " + t for t in failed] + ["  log: " + log]))
                if timed_out:
                    problems.append("TIMED OUT after %ds: %s\n  not run: %s\n  log: %s"
                                    % (args.timeout, ",".join(specs), ", ".join(missing) or "-", log))
                elif missing or proc.returncode not in (0, 1) or (proc.returncode == 1 and not failed):
                    tail = "".join(open(log, errors="replace").readlines()[-15:])
                    problems.append("xctest exit %s for %s; not run: %s\n  log: %s\n%s"
                                    % (proc.returncode, ",".join(specs), ", ".join(missing) or "-", log, tail))

    threads = [threading.Thread(target=worker, args=(i + 1,)) for i in range(max(1, args.workers))]
    for t in threads: t.start()
    for t in threads: t.join()

    # Remember durations for the next run's split and order.
    if not args.filter:
        known = {}
    known.update({t: round(sec, 3) for t, (_, sec) in results.items()})
    json.dump(known, open(timings_path, "w"), indent=0, sort_keys=True)

    not_run = [t for t in tests if t not in results]
    if not_run and not problems:
        problems.append("listed but never run:\n  " + "\n  ".join(not_run))
    for p in problems:
        print(p)
    ran = [results[t] for t in tests if t in results]
    skipped = sum(1 for s, _ in ran if s == "skipped")
    failures = sum(1 for s, _ in ran if s == "failed")
    wall = time.time() - started
    print("Executed %d tests, with %d tests skipped and %d failures (0 unexpected) in %.3f (%.3f) seconds"
          % (len(ran), skipped, failures, sum(sec for _, sec in ran), wall))
    print("test-fast: %d of %d listed tests ran in %d processes on %d workers, %.1f s wall clock%s"
          % (len(ran), len(tests), len(units), args.workers, wall, "" if not problems else "; FAILED"))
    sys.exit(1 if problems or len(ran) != len(tests) else 0)


if __name__ == "__main__":
    main()
