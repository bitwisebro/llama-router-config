#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MODEL_DIR="$SCRIPT_DIR"
PRESET_FILE="$SCRIPT_DIR/models.ini"
PORT=1111
CONTEXT=0
THREADS=6
IDLE_SECONDS=300
LAN=0

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --model-dir DIR       Directory containing .gguf models (default: $SCRIPT_DIR)
  --preset-file FILE    INI preset file (default: $SCRIPT_DIR/models.ini)
  --port PORT           Listening port (default: 1111)
  --context N           Explicit -c override; 0 uses preset value (default: 0)
  --threads N           CPU threads -t (default: 6)
  --idle-seconds N      Idle unload timeout in seconds (default: 300)
  --lan                 Bind to 0.0.0.0 and display LAN URLs
  -h, --help            Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --model-dir)    MODEL_DIR="$2"; shift 2 ;;
        --preset-file)  PRESET_FILE="$2"; shift 2 ;;
        --port)         PORT="$2"; shift 2 ;;
        --context)      CONTEXT="$2"; shift 2 ;;
        --threads)      THREADS="$2"; shift 2 ;;
        --idle-seconds) IDLE_SECONDS="$2"; shift 2 ;;
        --lan)          LAN=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *)              echo "Error: Unknown option '$1'" >&2; usage; exit 1 ;;
    esac
done

HOST_IP="127.0.0.1"
if [[ "$LAN" -eq 1 ]]; then
    HOST_IP="0.0.0.0"
fi
DISPLAY_URL="http://127.0.0.1:${PORT}"

# 1. Verify llama-server & MODEL_DIR
SERVER_PATH="$(command -v llama-server || true)"
if [[ -z "$SERVER_PATH" ]]; then
    echo "Error: llama-server not found. Check PATH." >&2
    exit 1
fi
if [[ ! -d "$MODEL_DIR" ]]; then
    echo "Error: Model directory not found: $MODEL_DIR" >&2
    exit 1
fi

# 2. Port conflict check
if command -v ss >/dev/null 2>&1; then
    if ss -ltn "sport = :$PORT" 2>/dev/null | tail -n +2 | grep -q .; then
        echo "Error: Port $PORT is already in use." >&2
        exit 1
    fi
elif command -v lsof >/dev/null 2>&1; then
    if lsof -iTCP:"$PORT" -sTCP:LISTEN -Pn >/dev/null 2>&1; then
        echo "Error: Port $PORT is already in use." >&2
        exit 1
    fi
fi

# 3. Dynamic version parsing
VERSION="Unknown"
BUILD="Unknown"
VERSION_OUTPUT="$("$SERVER_PATH" --version 2>&1 || true)"
if [[ "$VERSION_OUTPUT" =~ version:[[:space:]]*([^[:space:]]+)[[:space:]]*\(build[[:space:]]*([0-9]+),[[:space:]]*commit[[:space:]]*([a-f0-9]+)\) ]]; then
    VERSION="${BASH_REMATCH[1]}"
    BUILD="${BASH_REMATCH[2]} (${BASH_REMATCH[3]})"
fi

# 4. GPU snapshot (nvidia-smi)
GPU_INFO="Unavailable"
if command -v nvidia-smi >/dev/null 2>&1; then
    RAW_GPU="$(nvidia-smi --query-gpu=name,memory.used,memory.total,temperature.gpu --format=csv,noheader,nounits 2>/dev/null | head -n 1 || true)"
    if [[ -n "$RAW_GPU" ]]; then
        IFS=',' read -r g_name g_used g_total g_temp <<< "$RAW_GPU"
        g_name="$(echo "$g_name" | xargs)"
        g_used="$(echo "$g_used" | xargs)"
        g_total="$(echo "$g_total" | xargs)"
        g_temp="$(echo "$g_temp" | xargs)"
        GPU_INFO="${g_name} | VRAM: ${g_used} / ${g_total} MB | Temp: ${g_temp}C"
    fi
fi

# 4b. Compute backend & devices (llama-server --list-devices)
BACKENDS=()
DEVICES=()
while IFS= read -r line; do
    trimmed="$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    if [[ "$trimmed" =~ ^([A-Za-z]+)[0-9]+: ]]; then
        DEVICES+=("$trimmed")
        b="${BASH_REMATCH[1]}"
        already=0
        for existing in "${BACKENDS[@]+"${BACKENDS[@]}"}"; do
            if [[ "$existing" == "$b" ]]; then
                already=1
                break
            fi
        done
        if [[ "$already" -eq 0 ]]; then
            BACKENDS+=("$b")
        fi
    fi
done < <("$SERVER_PATH" --list-devices 2>/dev/null || true)

if [[ "${#BACKENDS[@]}" -gt 0 ]]; then
    BACKEND_NAME="$(IFS=', '; echo "${BACKENDS[*]}")"
else
    BACKEND_NAME="CPU"
fi

# 5. Model & mmproj discovery
MODELS=()
MMPROJ_COUNT=0
while IFS= read -r f; do
    base="$(basename "$f")"
    if [[ "$base" == *mmproj* ]]; then
        MMPROJ_COUNT=$((MMPROJ_COUNT + 1))
    else
        MODELS+=("$f")
    fi
done < <(find "$MODEL_DIR" -type f -name "*.gguf" 2>/dev/null | sort)

HAS_PRESET=0
if [[ -f "$PRESET_FILE" ]]; then
    HAS_PRESET=1
fi

# Colors
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
RED='\033[0;31m'
DARK_YELLOW='\033[0;33m'
NC='\033[0m'

# 6. Banner
clear 2>/dev/null || true
echo -e "${CYAN}==================================================${NC}"
echo -e "${CYAN}             LLAMA.CPP MODEL ROUTER               ${NC}"
echo -e "${CYAN}==================================================${NC}"

echo -e "\n${YELLOW}[ VERSION ]${NC}"
echo "  llama.cpp  : $VERSION | Build: $BUILD"
echo "  Executable : $SERVER_PATH"

echo -e "\n${YELLOW}[ HARDWARE & TUNING ]${NC}"
echo "  Backend    : $BACKEND_NAME"
if [[ "${#DEVICES[@]}" -gt 0 ]]; then
    echo "  Devices    : ${DEVICES[0]}"
    for ((i = 1; i < ${#DEVICES[@]}; i++)); do
        echo "               ${DEVICES[$i]}"
    done
fi
echo "  GPU        : $GPU_INFO"
if [[ "$HAS_PRESET" -eq 1 ]]; then
    echo "  Defaults   : Loaded from preset INI (per-model overrides enabled)"
else
    echo "  VRAM Fit   : Auto (-ngl auto, 512 MiB margin) | FlashAttn: On | KV: q8_0"
fi
echo "  CPU / RAM  : $THREADS threads | RAM Cache: 2048 MiB | Idle Sleep: ${IDLE_SECONDS}s"
if [[ "$HAS_PRESET" -eq 1 ]]; then
    echo "  Presets    : $PRESET_FILE"
else
    echo "  Presets    : None (using CLI defaults)"
fi

echo -e "\n${YELLOW}[ MODELS IN $MODEL_DIR ] (${#MODELS[@]} models, $MMPROJ_COUNT mmproj)${NC}"
if [[ "${#MODELS[@]}" -eq 0 ]]; then
    echo -e "  ${RED}(No .gguf models found)${NC}"
else
    for m in "${MODELS[@]}"; do
        name="$(basename "$m")"
        bytes="$(wc -c < "$m" | tr -d '[:space:]')"
        size_gb="$(awk -v b="$bytes" 'BEGIN { printf "%.2f", b / 1073741824 }')"
        printf "  - %-42s %6s GB\n" "$name" "$size_gb"
    done
fi

echo -e "\n${YELLOW}[ ENDPOINTS ]${NC}"
echo "  Web UI     : $DISPLAY_URL"
echo "  OpenAI API : $DISPLAY_URL/v1"
echo "  Chat API   : $DISPLAY_URL/v1/chat/completions"
echo "  Models     : $DISPLAY_URL/v1/models"
if [[ "$LAN" -eq 1 ]]; then
    LAN_IPS=()
    if command -v hostname >/dev/null 2>&1 && hostname -I >/dev/null 2>&1; then
        for ip in $(hostname -I 2>/dev/null); do
            if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$ip" != "127.0.0.1" && "$ip" != 169.254.* ]]; then
                LAN_IPS+=("$ip")
            fi
        done
    elif command -v ip >/dev/null 2>&1; then
        while IFS= read -r ip; do
            if [[ "$ip" != "127.0.0.1" && "$ip" != 169.254.* ]]; then
                LAN_IPS+=("$ip")
            fi
        done < <(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1)
    elif command -v ifconfig >/dev/null 2>&1; then
        while IFS= read -r ip; do
            if [[ "$ip" != "127.0.0.1" && "$ip" != 169.254.* ]]; then
                LAN_IPS+=("$ip")
            fi
        done < <(ifconfig 2>/dev/null | awk '/inet / {print $2}')
    fi

    if [[ "${#LAN_IPS[@]}" -gt 0 ]]; then
        for ip in "${LAN_IPS[@]}"; do
            echo "  LAN URL    : http://${ip}:${PORT}"
        done
    else
        echo "  LAN Bind   : 0.0.0.0:$PORT"
    fi
    echo -e "  ${DARK_YELLOW}Warning    : LAN mode is exposed without --api-key (trusted networks only).${NC}"
fi

echo -e "\n${GREEN}[ STATUS ] Starting router (Ctrl+C to stop)...${NC}"
echo -e "${CYAN}==================================================${NC}\n"

# 7. Build args & start router
ARGS=(
    "--models-dir" "$MODEL_DIR"
    "--models-max" "1"
    "-t" "$THREADS"
    "--cache-ram" "2048"
    "--sleep-idle-seconds" "$IDLE_SECONDS"
    "--host" "$HOST_IP"
    "--port" "$PORT"
)

if [[ "$HAS_PRESET" -eq 1 ]]; then
    ARGS+=("--models-preset" "$PRESET_FILE")
else
    ARGS+=(
        "--fit" "on"
        "--fit-target" "512"
        "--fit-ctx" "4096"
        "-ngl" "auto"
        "-fa" "on"
        "-ctk" "q8_0"
        "-ctv" "q8_0"
        "--parallel" "1"
    )
fi

if [[ "$CONTEXT" -gt 0 ]]; then
    ARGS+=("-c" "$CONTEXT")
elif [[ "$HAS_PRESET" -eq 0 ]]; then
    ARGS+=("-c" "8192")
fi

exec "$SERVER_PATH" "${ARGS[@]}"
