# Local llama.cpp Model Router

Local router setup for serving GGUF models with [`llama-server`](https://github.com/ggml-org/llama.cpp) on Windows (tuned for **NVIDIA GeForce GTX 1650 — 4 GB VRAM**, **AMD Ryzen 5 4600H**, **16 GB RAM**, **Vulkan** backend via WinGet `ggml.llamacpp`).

Only scripts, presets, and documentation are tracked in Git. All model weights (`*.gguf`) and multimodal projectors are ignored via `.gitignore`.

## Folder Structure

```text
C:\Models\
├── start-llama-router.ps1      # Windows PowerShell launcher
├── start-llama-router.sh       # Linux/macOS Bash launcher
├── models.ini                  # Shared defaults ([*]) and per-model presets
├── README.md
├── .gitignore
├── Gemma-3-1B-Q4_K_M.gguf      # (ignored)
├── Qwen3-1.7B-Q4_K_M.gguf      # (ignored)
├── Qwen3-4B-Q4_K_M.gguf        # (ignored)
└── Qwen2.5-VL-3B\              # (ignored contents)
    ├── Qwen2.5-VL-3B-Q4_K_M.gguf
    └── mmproj-Qwen2.5-VL-3B-Q8_0.gguf
```

> **Tip:** Vision models stay in their own subfolder alongside their `mmproj` file so `llama-server --models-dir` pairs them cleanly.

## Models & Presets (`models.ini`)

Shared defaults under `[*]`:
- `ctx-size = 8192`, `fit = on`, `fit-target = 512`, `fit-ctx = 4096`
- `flash-attn = on`, `cache-type-k = q8_0`, `cache-type-v = q8_0`
- `n-gpu-layers = auto`, `parallel = 1`

Per-model overrides:

| Model Preset | Size | Context | Key Overrides |
| --- | ---: | ---: | --- |
| `Gemma-3-1B-Q4_K_M` | 0.75 GiB | 16384 | Inherits `[*]` |
| `Qwen3-1.7B-Q4_K_M` | 1.19 GiB | 16384 | `# reasoning = off` (commented toggle) |
| `Qwen2.5-VL-3B` | 1.80 + 0.79 GiB | 4096 | `mmproj-offload = false`, `image-max-tokens = 1024` |
| `Qwen3-4B-Q4_K_M` | 2.33 GiB | 8192 | `fit-target = 320`, `# reasoning = off` (commented toggle) |

## Prerequisites

- `llama-server` installed and on `PATH`:
  ```powershell
  winget install ggml.llamacpp
  ```
- Place your `.gguf` files in `C:\Models` matching the paths in `models.ini`.

## Usage

### Windows (PowerShell)

Start the router with default settings (localhost only, port `1111`):

```powershell
.\start-llama-router.ps1
```

Common options:

```powershell
# Custom port and CPU thread count
.\start-llama-router.ps1 -Port 8080 -Threads 6

# Override context size across all models
.\start-llama-router.ps1 -Context 4096

# Adjust idle unload timeout (seconds)
.\start-llama-router.ps1 -IdleSeconds 600

# Expose on local network (0.0.0.0) — trusted networks only (no --api-key configured)
.\start-llama-router.ps1 -Lan

# Use a different folder or preset file
.\start-llama-router.ps1 -ModelDir "F:\Models" -PresetFile "F:\Models\models.ini"
```

### Linux / macOS (Bash)

```bash
chmod +x ./start-llama-router.sh
./start-llama-router.sh

# Common options
./start-llama-router.sh --port 8080 --threads 6
./start-llama-router.sh --context 4096 --idle-seconds 600 --lan
./start-llama-router.sh --model-dir ~/models --preset-file ~/models/models.ini
```

### Parameters

| Parameter | Default | Description |
| --- | --- | --- |
| `-ModelDir` | `C:\Models` | Directory scanned for `.gguf` models |
| `-PresetFile` | `C:\Models\models.ini` | INI preset file for router defaults and overrides |
| `-Port` | `1111` | Listening port |
| `-Context` | `0` | Explicit `-c` override (`0` uses preset value) |
| `-Threads` | `6` | CPU threads (`-t`) |
| `-IdleSeconds` | `300` | Seconds before unloading idle model from VRAM |
| `-Lan` | off | Bind to `0.0.0.0` and display detected LAN IPv4 URLs |

### Endpoints

- **Web UI:** `http://127.0.0.1:1111`
- **OpenAI-compatible API:** `http://127.0.0.1:1111/v1`
- **Chat Completions:** `POST http://127.0.0.1:1111/v1/chat/completions`
- **Models & resolved args:** `http://127.0.0.1:1111/models` (and `/v1/models`)

## Notes

- **Backend:** WinGet's `ggml.llamacpp` package ships with the **Vulkan** backend (`start-llama-router.ps1` prints the active backend and detected devices via `llama-server --list-devices`).
- **One model at a time:** `--models-max 1` automatically unloads the previous model before loading the next, keeping VRAM clean on a 4 GB card.
- **RAM cache:** `--cache-ram 2048` caps prompt cache memory at 2048 MiB.
- **Qwen2.5-VL-3B:** `mmproj-offload = false` keeps the 806 MiB vision encoder on CPU so LLM decoding stays on GPU without exhausting 4 GB VRAM.
- **Qwen3-4B:** `fit-target = 320` keeps all 37/37 layers on `Vulkan0` at `ctx-size = 8192`. If desktop/browser VRAM spikes cause pressure, lower `ctx-size` to `6144`.
- **CUDA compatibility note:** Tested with NVIDIA driver `617.42` (`CUDA UMD 13.4`) — `llama.cpp` `b13710`/`b13682` `cuda-12.4` hung on first kernel launch and `cuda-13.5` failed the PTX toolchain check (`13.5 > 13.4`). Re-test CUDA once a driver supporting CUDA 13.5+ is installed.
