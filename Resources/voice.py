"""Peek's voice. Reads {"id","text","voice"} lines, writes {"id","rate","pcm","words"} lines. Runs offline on this Mac.

Chatterbox Turbo does the talking. Kokoro steps in if Chatterbox isn't installed or trips over a sentence.
"""
import base64, glob, json, os, queue, re, sys, threading
os.environ["HF_HUB_OFFLINE"] = "1"
out = os.fdopen(os.dup(1), "w", buffering=1); os.dup2(2, 1)   # libraries that print can't break the JSON
import numpy as np
import mlx.core as mx
from mlx_audio.tts.utils import load_model

RATE = 24000
HUB = os.environ.get("HF_HUB_CACHE") or os.path.join(os.environ.get("HF_HOME") or os.path.expanduser("~/.cache/huggingface"), "hub")
HERE = os.path.dirname(os.path.abspath(__file__))
try: mx.set_cache_limit(256 * 1024 * 1024)
except AttributeError: pass

def have(repo): return bool(glob.glob(f"{HUB}/models--{repo.replace('/', '--')}/snapshots/*/config.json"))

SAY = [(r"(?<=\d)\s?GB\b", " gigabytes"), (r"(?<=\d)\s?MB\b", " megabytes"), (r"(?<=\d)\s?KB\b", " kilobytes"), (r"(?<=\d)\s?TB\b", " terabytes"),
       (r"(?<=\d)\s?GHz\b", " gigahertz"), (r"(?<=\d)\s?ms\b", " milliseconds"), (r"(?<![\d$.])(\d+)\.(\d+)(?![\d.])", r"\1 point \2"),
       (r"\be\.g\.", "for example"), (r"\bi\.e\.", "that is"), (r"\s&\s", " and "),
       (r"⌘", "command "), (r"⌥", "option "), (r"⌃", "control "), (r"⇧", "shift "), (r"\s*[—–]\s*", ", "), (r"[\[\]<>{}]", " ")]
def spoken(t):
    for a, b in SAY: t = re.sub(a, b, t)
    return re.sub(r"\s+", " ", t).strip()

class Chatterbox:
    REPO = "mlx-community/chatterbox-turbo-8bit"
    def __init__(self):
        self.m = load_model(self.REPO); self.voices = {"natural": self.m._conds}
    def __call__(self, text, voice):
        if voice not in self.voices:
            ref = f"{HERE}/voices/{voice}.wav"
            if os.path.exists(ref): self.m.prepare_conditionals(ref); self.voices[voice] = self.m._conds
            else: voice = "natural"
        self.m._conds = self.voices[voice]
        say = spoken(text)
        for seed in (7, 21):
            mx.random.seed(seed)
            x = np.concatenate([np.array(r.audio, dtype=np.float32).ravel() for r in self.m.generate(say, temperature=0.7)])
            x, _ = trim(x)
            if 0.025 * len(say) < len(x) / RATE < 1.8 + 0.12 * len(say): return x, timing(text, x)   # not cut short, not rambling
        raise ValueError("rambled")

class Kokoro:
    REPO = "mlx-community/Kokoro-82M-bf16"
    def __init__(self): self.m = load_model(self.REPO)
    def __call__(self, text, voice):
        path = glob.glob(f"{HUB}/models--{self.REPO.replace('/', '--')}/snapshots/*/voices/{voice if '_' in voice else 'af_heart'}.safetensors")[0]
        pipe = self.m._get_pipeline("b" if voice[0] == "b" else "a")
        parts = [np.array(r.audio, dtype=np.float32).ravel() for r in pipe(text, voice=path, speed=1.04) if r.audio is not None]
        x, _ = trim(np.concatenate(parts)); return x, timing(text, x)

def trim(x):
    loud = np.flatnonzero(np.abs(x) > 0.006)
    if not len(loud): return x, 0
    a, b = max(0, loud[0] - 700), min(len(x), loud[-1] + 3600)
    return x[a:b], a

def timing(text, x):
    """When each word starts: share the voiced time out by word length, so pauses fall between words."""
    n = 240; f = x[:len(x) // n * n].reshape(-1, n); r = np.sqrt((f ** 2).mean(1))
    voiced = np.cumsum(r > max(0.012, 0.08 * r.max() if len(r) else 0)); total = voiced[-1] if len(voiced) else 0
    words = [(m.start(), 1.2 + sum(3 if c.isdigit() else 1 for c in m.group() if c.isalnum())) for m in re.finditer(r"\S+", text) if re.search(r"\w", m.group())]
    if not total or not words: return []
    share, at, res = sum(w for _, w in words), 0.0, []
    for i, w in words:
        res.append([len(text[:i].encode("utf-16-le")) // 2, round(float(np.searchsorted(voiced, max(1, at / share * total))) * n / RATE, 3)]); at += w
    return res

engines = {}
def engine(kind):
    if kind not in engines: engines[kind] = kind()
    return engines[kind]
order = [k for k in (Chatterbox, Kokoro) if have(k.REPO)]
if not order: print(json.dumps({"fatal": "no voice model"}), file=out); sys.exit(1)
engine(order[0])("Ready to talk.", "natural")
print(json.dumps({"ready": order[0].__name__}), file=out)

jobs, dropped = queue.Queue(), [0]
def listen():
    for line in sys.stdin:
        q = json.loads(line)
        if "drop" in q: dropped[0] = q["drop"]
        else: jobs.put(q)
    jobs.put(None)
threading.Thread(target=listen, daemon=True).start()

while (q := jobs.get()) is not None:
    if q["id"] <= dropped[0]: continue   # you interrupted: nobody is waiting for this one
    err = "nothing to say"
    for kind in order:
        try:
            x, w = engine(kind)(q["text"], q["voice"])
            print(json.dumps({"id": q["id"], "rate": RATE, "by": kind.__name__, "words": w, "pcm": base64.b64encode(x.astype("<f4").tobytes()).decode()}), file=out); break
        except Exception as e: err = str(e)
    else: print(json.dumps({"id": q["id"], "error": err}), file=out)
