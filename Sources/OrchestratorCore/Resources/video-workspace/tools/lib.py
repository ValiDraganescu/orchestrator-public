"""Shared by every tool: where things are, cached analysis, the edit file. Not a tool itself."""
import hashlib, json, os, shutil, subprocess, sys, time
from pathlib import Path

HOME = Path(__file__).resolve().parent.parent
CACHE = HOME / "cache"
PROJECTS = HOME / "projects"
RATE = 16000                 # analysis audio
HOP = 0.01                   # one sound-level reading every 10 ms
FONT = "/System/Library/Fonts/Helvetica.ttc"

def die(msg):
    sys.exit(f"error: {msg}")

def orc():
    """The app's `orc` (the Video tab's engine and its speech model), from $ORCHESTRATOR_BIN, which every
    Orchestrator terminal and the tab's own runs set. None outside the app."""
    path = os.environ.get("ORCHESTRATOR_BIN")
    return path if path and Path(path).exists() else None

def _bin(name):
    """ffmpeg / ffprobe: the app's own (Orchestrator.app/Contents/Helpers/bin), else one on PATH."""
    if orc():
        shipped = Path(orc()).resolve().parent.parent / "Helpers/bin" / name
        if shipped.exists(): return str(shipped)
    return shutil.which(name) or die(f"{name} not found: Orchestrator ships it in Orchestrator.app/Contents/Helpers/bin; run the tools from an Orchestrator terminal")

def run(args, **kw):
    r = subprocess.run([str(a) for a in args], capture_output=True, text=True, **kw)
    if r.returncode:
        die(f"{Path(str(args[0])).name} failed:\n{r.stderr[-2000:]}")
    return r

def ffmpeg(*args):
    return run([_bin("ffmpeg"), "-nostdin", "-hide_banner", "-loglevel", "error", "-y", *args])

def ffmpeg_log(*args):
    """ffmpeg at info level, for filters that report in the log."""
    return run([_bin("ffmpeg"), "-nostdin", "-hide_banner", "-y", *args]).stderr

def probe(path):
    return json.loads(run([_bin("ffprobe"), "-v", "error", "-show_format", "-show_streams", "-of", "json", path]).stdout)

def duration(path):
    return float(probe(path)["format"]["duration"])

def cache_dir(path):
    """One folder per version of a file (path + size + date)."""
    p = Path(path).expanduser().resolve()
    if not p.exists():
        die(f"no such file: {p}")
    s = p.stat()
    d = CACHE / hashlib.sha256(f"{p}|{s.st_size}|{s.st_mtime_ns}".encode()).hexdigest()[:16]
    d.mkdir(parents=True, exist_ok=True)
    return d

def wav(path, track=0):
    """Mono 16 kHz copy of one audio track."""
    out = cache_dir(path) / f"track{track}.wav"
    if not out.exists():
        ffmpeg("-i", path, "-map", f"0:a:{track}", "-ac", "1", "-ar", RATE, "-c:a", "pcm_s16le", out)
    return out

def samples(path, track=0):
    import numpy as np, wave
    with wave.open(str(wav(path, track))) as w:
        return np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768

def levels(path, track=0):
    """Sound level in dB, one value per HOP."""
    import numpy as np
    a, n = samples(path, track), int(RATE * HOP)
    a = a[: len(a) // n * n].reshape(-1, n)
    return 20 * np.log10(np.maximum(np.sqrt((a ** 2).mean(axis=1)), 1e-5))

def speech_threshold(db):
    """Level above which something is audible: well above the room, well under the voice."""
    import numpy as np
    floor, voice = np.percentile(db, 10), np.percentile(db, 97)
    return floor + (voice - floor) * 0.45

def words(path, track=0):
    """[{word,start,end}] in seconds. The speech model gives the words; the sound corrects the
    ends, because the model stretches a word over the silence that follows it."""
    out = cache_dir(path) / f"words{track}.json"
    if not out.exists():
        raw = cache_dir(path) / f"asr{track}.json"
        # Parakeet TDT v2 on this Mac, through the app (`orc video words`; the model dictation uses).
        run([orc() or die("words need the app's orc ($ORCHESTRATOR_BIN): run the tools from an Orchestrator terminal"),
             "video", "words", wav(path, track), "--out", raw])
        db = levels(path, track); thr = speech_threshold(db); ws = []
        for w in json.loads(raw.read_text()).get("wordTimings") or []:
            s, e = w["startTime"], w["endTime"]
            # The word ends at the first 0.25 s of quiet after it begins.
            i = int(s / HOP); last = None; quiet = 0
            while i < min(int(e / HOP), len(db)):
                if db[i] > thr: last = i; quiet = 0
                elif last is not None:
                    quiet += 1
                    if quiet * HOP >= 0.25: break
                i += 1
            end = e if last is None else min(e, (last + 1) * HOP)
            ws.append({"word": w["word"], "start": round(s, 2), "end": round(max(end, s + 0.05), 2)})
        out.write_text(json.dumps(ws))
    return json.loads(out.read_text())

WRITTEN = {}

def save_edit(d, edit):
    """Write an edit loaded with load_edit back, its source paths as they were written."""
    out = dict(edit); out["sources"] = WRITTEN.get(id(edit), edit["sources"])
    (d / "edit.json").write_text(json.dumps(out, indent=2, ensure_ascii=False) + "\n")

def load_edit(project):
    """(folder, edit) for a project name or folder. A video with scenes has no "clips" of its own: its scenes'
    sources are merged into edit["sources"] (full paths, like the rest), and parts(d, edit) gives the clips."""
    d = Path(project) if (Path(project) / "edit.json").exists() else PROJECTS / project
    f = d / "edit.json"
    if not f.exists():
        die(f"no edit.json in {d}")
    edit = json.loads(f.read_text())
    # Sources may be relative to the video's folder (media/…): the tools get full paths, save_edit writes them back as they were.
    WRITTEN[id(edit)] = dict(edit.get("sources", {}))
    full = lambda v: str(d / v) if not v.startswith(("/", "~")) else os.path.expanduser(v)
    edit["sources"] = {k: full(v) for k, v in edit.get("sources", {}).items()}
    for name in edit.get("scenes", []):
        for k, v in load_scene(d, name).get("sources", {}).items(): edit["sources"].setdefault(k, full(v))
    for label, part, _ in parts(d, edit):
        for n, c in enumerate(part.get("clips", []), 1):
            where = f"clip {n}" + (f" of scene {label}" if label else "")
            if c["src"] not in edit["sources"]: die(f"{where}: unknown source {c['src']!r}")
            if not c["in"] < c["out"]: die(f"{where}: in must be before out")
    return d, edit

# ---- Scenes: a video can be scenes one after another, each in projects/<name>/scenes/<scene>.json with its own
# clips, blurs and layers, every time in it counted from the scene's start. edit.json then lists them ("scenes")
# and keeps what is the whole video's (size, sources, music over all of it). The engine puts them together.

def scene_path(d, name):
    return Path(d) / "scenes" / f"{name}.json"

def load_scene(d, name):
    f = scene_path(d, name)
    if not f.exists(): return {}
    try: return json.loads(f.read_text())
    except json.JSONDecodeError as e: die(f"{f} is not valid JSON: {e}")

def save_scene(d, name, scene):
    f = scene_path(d, name); f.parent.mkdir(exist_ok=True)
    f.write_text(json.dumps(scene, indent=2, ensure_ascii=False) + "\n")

def parts(d, edit):
    """[(scene name or "", the dict holding its clips, a function that saves it)]: the edit itself when it has
    no scenes, else each scene's file."""
    if "scenes" not in edit: return [("", edit, lambda: save_edit(d, edit))]
    out = []
    for name in edit["scenes"]:
        s = load_scene(d, name)
        out.append((name, s, (lambda n, s: lambda: save_scene(d, n, s))(name, s)))
    return out

def edit_map(d):
    """Where every scene, clip and layer is in the finished video, from the engine (`orc video map`):
    {"duration", "fps", "scenes": [{name, n, file, start, end, main_end, clips, layers}],
     "clips": [{n, scene, sn, src, in, out, speed, silent, at, length, transition, overlap}],
     "layers": [{n, scene, sn, kind, label, from, to}], "warnings"}. sn is the number in its scene's file."""
    orc = engine() or die("the app's video engine is missing (`$ORCHESTRATOR_BIN video`): run this from the Video tab's agent terminal")
    r = subprocess.run([orc, "video", "map", str(Path(d) / "edit.json")], capture_output=True, text=True)
    if r.returncode != 0: die(r.stderr.strip() or r.stdout.strip() or "the engine could not read the edit")
    return json.loads(r.stdout)

def scene_span(m, name):
    """A scene of edit_map's, or die naming the ones there are."""
    for s in m["scenes"]:
        if s["name"] == name: return s
    die(f"no scene {name!r}" + (f" (scenes: {', '.join(s['name'] for s in m['scenes'])})" if m["scenes"] else " (the video has no scenes)"))

def engine():
    """The app's video engine (`orc video`: the Video tab's own drawing, so the file looks as the tab plays it),
    or None outside the app."""
    return orc()

def app(cmd, args=None):
    """Ask the app over this terminal's control socket ($ORCHESTRATOR_SOCKET, set in every Orchestrator terminal).
    The result, or None when there is no app to ask."""
    import socket, uuid
    path = os.environ.get("ORCHESTRATOR_SOCKET")
    if not path or not Path(path).exists(): return None
    rid = str(uuid.uuid4())
    args = dict(args or {})
    # Which terminal asks: a video's agent can be one of its project's terminals, on that project's socket.
    if os.environ.get("ORCHESTRATOR_SESSION_ID"): args.setdefault("session_id", os.environ["ORCHESTRATOR_SESSION_ID"])
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(30); s.connect(path)
        s.sendall((json.dumps({"id": rid, "cmd": cmd, "args": args}) + "\n").encode())
        buf = b""
        while True:
            chunk = s.recv(65536)
            if not chunk: return None
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                msg = json.loads(line)
                if msg.get("id") == rid:
                    if not msg.get("ok"): die(f"the app refused {cmd}: {msg.get('error')}")
                    return msg.get("result")

# Where each file in a video's media/ came from: projects/<name>/credits.json (in git, unlike media/).
# {"files": {"media/NAME": {"source": "yours"|"made"|"pexels"|…, …}}}. tools/add records the user's files,
# tools/stock what it brings in and what you made; render writes the credits the video needs.

def load_credits(d):
    f = Path(d) / "credits.json"
    return json.loads(f.read_text()) if f.exists() else {"files": {}}

def record_credit(d, file, entry):
    """Record (or replace) where media/FILE came from."""
    credits = load_credits(d); rel = str(Path(file).resolve().relative_to(Path(d).resolve())) if Path(file).is_absolute() else str(file)
    credits["files"][rel] = entry
    (Path(d) / "credits.json").write_text(json.dumps(credits, indent=2, ensure_ascii=False) + "\n")

def used_media(d, edit):
    """The media/ files an edit uses: its sources and every path in its layers."""
    d = Path(d).resolve(); used = set()
    def walk(v):
        if isinstance(v, dict): [walk(x) for x in v.values()]
        elif isinstance(v, list): [walk(x) for x in v]
        elif isinstance(v, str) and ("media/" in v):
            p = Path(v) if v.startswith("/") else d / v
            try: used.add(str(p.resolve().relative_to(d)))
            except ValueError: pass
    walk(edit.get("sources", {})); walk(edit.get("layers", []))
    for name in edit.get("scenes", []):
        s = load_scene(d, name); walk(s.get("sources", {})); walk(s.get("layers", []))
    return sorted(used)

def credits_text(d, edit):
    """(text for the video's description, files the edit uses with no record)."""
    files = load_credits(d)["files"]; owed, thanks, missing = [], [], []
    # A video made before credits.json existed has none: nothing is "missing" there until something is recorded.
    recording = (Path(d) / "credits.json").exists()
    for rel in used_media(d, edit):
        e = files.get(rel)
        if e is None:
            if recording: missing.append(rel)
            continue
        if e.get("source") in ("yours", "made"): continue
        (owed if e.get("credit_required") else thanks).append(e.get("credit") or rel)
    lines = []
    if owed: lines += ["Credits (required by their licences):"] + [f"- {c}" for c in dict.fromkeys(owed)]
    if thanks: lines += ([""] if lines else []) + ["Also used, free to use (credit appreciated):"] + [f"- {c}" for c in dict.fromkeys(thanks)]
    return "\n".join(lines), missing

# ---- Proposals: what the agent offers the user, shown as cards in the Video tab (cache/proposals/<video>.json).

PROPOSALS = CACHE / "proposals"

def propose(project, items, note="", get=""):
    """items: [{"n", "ref", "kind" (picture|video|sound), "title", "by", "library", "licence", "credit_required",
    "width", "height", "duration", "preview" (a local file: a thumbnail or the sound), "page"}]. A new proposal
    replaces the video's last one. get: the command that brings an item in, with REF where its ref goes."""
    if not (PROJECTS / project / "edit.json").exists(): die(f"no video {project}")
    PROPOSALS.mkdir(parents=True, exist_ok=True)
    f = PROPOSALS / f"{project}.json"
    tmp = f.with_suffix(".part")
    tmp.write_text(json.dumps({"video": project, "made": time.time(), "note": note, "get": get, "items": items},
                              indent=1, ensure_ascii=False) + "\n")
    tmp.rename(f)
    return f

def clip_frames(clip, fps):
    return max(1, round((clip["out"] - clip["in"]) / clip.get("speed", 1) * fps))

def clock(t):
    return f"{int(t // 60)}:{t % 60:05.2f}"

def sheet(shots, out, columns=2, width=960):
    """Contact sheet. shots: [(file, seconds, label)]."""
    from concurrent.futures import ThreadPoolExecutor
    from PIL import Image, ImageDraw, ImageFont
    import io
    def grab(s):
        r = subprocess.run([_bin("ffmpeg"), "-nostdin", "-loglevel", "error", "-ss", f"{max(0, s[1]):.3f}", "-i", str(s[0]),
                            "-frames:v", "1", "-vf", f"scale={width}:-2", "-f", "image2pipe", "-c:v", "png", "-"], capture_output=True)
        return Image.open(io.BytesIO(r.stdout)).convert("RGB") if r.stdout else None
    with ThreadPoolExecutor(8) as ex: pics = list(ex.map(grab, shots))
    size = next((p.size for p in pics if p), (width, width * 9 // 16)); font = ImageFont.truetype(FONT, width // 28)
    rows = -(-len(pics) // columns); page = Image.new("RGB", (columns * (size[0] + 6), rows * (size[1] + 6)), "black")
    for i, (p, s) in enumerate(zip(pics, shots)):
        p = p or Image.new("RGB", size, "maroon"); d = ImageDraw.Draw(p)
        box = d.textbbox((0, 0), s[2], font=font); w, h = box[2] + 16, box[3] + 12
        d.rectangle((p.width - w, p.height - h, p.width, p.height), fill="black"); d.text((p.width - w + 8, p.height - h + 4), s[2], fill="yellow", font=font)
        page.paste(p, (i % columns * (size[0] + 6), i // columns * (size[1] + 6)))
    page.save(out, quality=82)
    return out
