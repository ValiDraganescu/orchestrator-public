# Narrator setup: mlx-audio (Kokoro) on a fresh Mac

This is the step-by-step recipe for installing the local TTS backend that
Orchestrator's narrator shells out to. It reproduces the working dev setup on
a clean Apple Silicon Mac. Every step includes what can go wrong and how to
check it.

## What we're installing

- A local clone of [mlx-audio](https://github.com/Blaizzy/mlx-audio) under
  `~/git/dev/mlx-audio`.
- A dedicated Python 3.12 virtualenv at `~/git/dev/mlx-audio/.venv` with the
  package plus its `tts` extras installed editable.
- The Kokoro-82M bf16 model weights, pulled from HuggingFace on first use
  (cached in `~/.cache/huggingface`).

Orchestrator's `Sources/Orchestrator/Narrator.swift` hard-codes the defaults:

- Python binary: `~/git/dev/mlx-audio/.venv/bin/python`
- Model: `mlx-community/Kokoro-82M-bf16`
- Voice: `af_heart`

All three are overridable via `UserDefaults` (see the end of this doc).

## Requirements

- Apple Silicon Mac (M-series). mlx-audio leans on MLX which only ships for
  Apple Silicon — Intel is a non-starter.
- macOS 13+ (AVFoundation + modern python toolchains).
- Homebrew installed (standard dev setup).
- Shell: zsh (default on macOS).
- ~1.5 GB of free disk for Python deps + Kokoro weights.

## 1. Install system dependencies

### 1a. Xcode command-line tools

Required for any native Python wheel build.

```sh
xcode-select --install
```

Check: `xcode-select -p` should print a path. If it errors, accept the GUI
prompt that opened and wait for the install to finish.

### 1b. Homebrew (if not already installed)

```sh
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

Check: `brew --version` prints a version number.

### 1c. pyenv (for isolated Python versions)

We don't want to touch the system Python. pyenv lets us pin 3.12 just for
this project.

```sh
brew install pyenv
```

Add to your shell (`~/.zshrc`):

```sh
export PYENV_ROOT="$HOME/.pyenv"
[[ -d $PYENV_ROOT/bin ]] && export PATH="$PYENV_ROOT/bin:$PATH"
eval "$(pyenv init - zsh)"
```

Then reload: `exec zsh`.

Check: `pyenv --version` prints.

### 1d. Python 3.12 via pyenv

mlx-audio's `pyproject.toml` requires `python>=3.10`. 3.12 is the sweet spot —
MLX wheels are well-tested, and 3.14 (which may be your default system Python)
is too new for some transitively-required wheels.

```sh
pyenv install 3.12.7
```

Check: `pyenv versions` lists `3.12.7`.

### 1e. (Optional but recommended) ffmpeg

Not strictly required for the `wav` output format Orchestrator uses, but
mlx-audio's audio IO path pulls it in for some format conversions.

```sh
brew install ffmpeg
```

## 2. Clone mlx-audio

```sh
mkdir -p ~/git/dev
cd ~/git/dev
git clone https://github.com/Blaizzy/mlx-audio.git
cd mlx-audio
```

Check: `ls` shows `pyproject.toml`, `mlx_audio/`, `README.md`.

## 3. Create the virtualenv

```sh
cd ~/git/dev/mlx-audio
~/.pyenv/versions/3.12.7/bin/python -m venv .venv
```

Check: `./.venv/bin/python --version` prints `Python 3.12.7`.

**Do not `pyenv shell 3.12.7` as a substitute.** Orchestrator launches Python
non-interactively, outside any shell, so it needs a full path to the venv's
binary. Keeping the venv local means the path stays stable.

## 4. Install mlx-audio + TTS extras

```sh
cd ~/git/dev/mlx-audio
./.venv/bin/pip install --upgrade pip
./.venv/bin/pip install -e ".[tts]"
```

The `[tts]` extra pulls `tiktoken`, `pydub`, `sentencepiece` — needed for
text processing on Kokoro's pipeline.

Separately, Kokoro needs `misaki` (not in the `tts` extra for some reason):

```sh
./.venv/bin/pip install misaki
```

Check that the CLI entry point works:

```sh
./.venv/bin/python -m mlx_audio.tts.generate --help
```

You should see the full `--model`, `--text`, `--voice`, etc. argument list.

## 5. First-run smoke test (downloads Kokoro weights)

```sh
mkdir -p /tmp/mlx-audio-test
~/git/dev/mlx-audio/.venv/bin/python -m mlx_audio.tts.generate \
  --model mlx-community/Kokoro-82M-bf16 \
  --text "Hello from Orchestrator. The narrator is now using MLX audio." \
  --voice af_heart \
  --output_path /tmp/mlx-audio-test \
  --file_prefix smoke \
  --audio_format wav
```

**What happens:**

- First run: HuggingFace downloads ~325 MB of Kokoro weights + voices into
  `~/.cache/huggingface/hub/models--mlx-community--Kokoro-82M-bf16/`. Expect
  ~30 s on a fast connection.
- Subsequent runs: cached — model loads from disk in ~2 s, synthesis is ~1 s
  for a short sentence. Total wall time ~2.5–3 s per narration on an M-series
  laptop.

Play it back:

```sh
afplay /tmp/mlx-audio-test/smoke_000.wav
```

You should hear a warm, calm female American voice read the test sentence.
If you do — the install is done. Close the terminal and open Orchestrator;
the narrator will find the venv at the default path.

## 6. Verify Orchestrator picks it up

Launch Orchestrator, spawn a Claude terminal, set its narration mode to
**Every stop** or **End of turn** via the sidebar picker, and issue it any
task. You should hear a short spoken summary after each assistant turn (or
only at the end of the turn, respectively). Latency is ~2 s of Haiku
summary + ~2.5 s of Kokoro synthesis = ~4.5 s from turn-end to first spoken
syllable.

Troubleshoot by tailing the Orchestrator log:

```sh
tail -f ~/Library/Logs/Orchestrator/Orchestrator.log 2>/dev/null || \
tail -f ~/Library/Application\ Support/Orchestrator/logs/*.log
```

Narrator-specific lines are prefixed `Narrator:`.

## Config overrides

All three defaults are read from `UserDefaults` at the start of every
`speak(_:)` call, so changes take effect on the next narration — no rebuild
needed.

| Default key      | Meaning                                  | Example override value                         |
|------------------|------------------------------------------|-------------------------------------------------|
| `narratorPython` | Absolute path to the venv's `python`     | `/Users/you/code/mlx-audio/.venv/bin/python`    |
| `narratorModel`  | HuggingFace repo id of the MLX model     | `mlx-community/Kokoro-82M-4bit` (faster, lower quality) |
| `narratorVoice`  | Voice preset name                        | `af_bella`, `am_adam`, `bf_emma`, …             |

Example — switch to the 4-bit Kokoro (smaller, faster) with a British male
voice:

```sh
defaults write com.orchestrator.Orchestrator narratorModel "mlx-community/Kokoro-82M-4bit"
defaults write com.orchestrator.Orchestrator narratorVoice "bm_george"
```

(Replace `com.orchestrator.Orchestrator` with the actual bundle identifier
from `Info.plist` if it differs on your build.)

Kokoro's 54-voice list is in the upstream mlx-audio README under "Kokoro
TTS". Voice-prefix key: `af_*` American female, `am_*` American male, `bf_*`
British female, `bm_*` British male; other prefixes cover Japanese, Mandarin,
etc.

To reset:

```sh
defaults delete com.orchestrator.Orchestrator narratorModel
defaults delete com.orchestrator.Orchestrator narratorVoice
defaults delete com.orchestrator.Orchestrator narratorPython
```

## Trying a different model family

mlx-audio ships ~25 model families (Bark, Sesame CSM, Kyutai TTS, Orpheus,
VibeVoice, VoxCPM, …). Kokoro is the default because it's small and fast;
the tradeoff is voice variety over voice *control*.

To experiment, run the CLI manually first with the target model + voice +
any model-specific flags, confirm it produces a wav that sounds good, then
flip `narratorModel` / `narratorVoice` via `defaults write`. If the model
needs extra CLI flags that `Narrator.swift` doesn't pass, you'll need to
extend `generateWav()` in that file — the current argument list is the
minimum that Kokoro accepts.

## Upgrading mlx-audio

```sh
cd ~/git/dev/mlx-audio
git pull
./.venv/bin/pip install -e ".[tts]" --upgrade
```

The model weights are independent of the mlx-audio code — upgrading the
package doesn't re-download them. If a new model version ships under a
different HF repo id, update `narratorModel`.

## Uninstall

```sh
rm -rf ~/git/dev/mlx-audio
rm -rf ~/.cache/huggingface/hub/models--mlx-community--Kokoro-82M-bf16
defaults delete com.orchestrator.Orchestrator narratorPython 2>/dev/null
defaults delete com.orchestrator.Orchestrator narratorModel  2>/dev/null
defaults delete com.orchestrator.Orchestrator narratorVoice  2>/dev/null
```

Orchestrator's narrator will fail silently on the next `speak()` call
(missing python binary → `Log.info` line → no audio). Toggle narration mode
to **Off** on each Claude terminal to stop the failed-launch log spam.

## Why shell-out and not an embedded Python?

Orchestrator is a Swift/AppKit app. The options for TTS were:

1. `AVSpeechSynthesizer` — the v1 approach. Zero install friction, system
   voices. User found the voice quality unacceptable.
2. Bundle Python + mlx-audio + weights into the `.app`. Several hundred MB,
   Developer-ID-and-notarisation-hostile, fragile across macOS versions.
3. **Shell out to a user-installed Python venv.** Small Swift change, zero
   bundling cost, user controls everything. This is what we do.

The cost is ~2.5 s of Python startup + model load per narration. Acceptable
for a background supervision signal; unacceptable for real-time interactive
UX (not the goal here).
