#!/usr/bin/env bash

# Start SSH server if PUBLIC_KEY is set (enables remote access and dev-sync.sh)
if [ -n "$PUBLIC_KEY" ]; then
    mkdir -p ~/.ssh
    echo "$PUBLIC_KEY" > ~/.ssh/authorized_keys
    chmod 700 ~/.ssh
    chmod 600 ~/.ssh/authorized_keys

    # Generate host keys if they don't exist (removed during image build for security)
    for key_type in rsa ecdsa ed25519; do
        key_file="/etc/ssh/ssh_host_${key_type}_key"
        if [ ! -f "$key_file" ]; then
            ssh-keygen -t "$key_type" -f "$key_file" -q -N ''
        fi
    done

    service ssh start && echo "worker-comfyui: SSH server started" || echo "worker-comfyui: SSH server could not be started" >&2
fi

# ---------------------------------------------------------------------------
# v8 LICENSE-CLEAN BOOT-COPY (license gate: weights stay on the network volume)
# The YuE2 3B checkpoint (yue2_3b_bf16.safetensors) is CC BY-NC 4.0 and must
# NOT be baked into the public image, so it lives on the network volume.
# Copy it to the container's local disk BEFORE ComfyUI launches, so per-job
# weight reads hit local NVMe instead of the network volume. ~25 s once per
# cold worker (container disk is wiped); on FlashBoot revival the local copy
# already exists (size-matched) and the copy is skipped. Any failure here —
# volume unmounted, checkpoint absent, copy error — logs a WARNING and
# CONTINUES: the worker degrades to v1 behavior (ComfyUI reads the file
# straight from /runpod-volume via extra_model_paths.yaml). /comfyui/models
# is ComfyUI's first search root, so the local copy wins over the same-named
# volume file; if the local copy is absent the volume path is used as-is.
# ---------------------------------------------------------------------------
BOOT_COPY_SRC="/runpod-volume/models/checkpoints/yue2_3b_bf16.safetensors"
BOOT_COPY_DST="/comfyui/models/checkpoints/yue2_3b_bf16.safetensors"
if [ -f "$BOOT_COPY_SRC" ]; then
    SRC_SIZE="$(stat -c %s "$BOOT_COPY_SRC" 2>/dev/null || echo 0)"
    DST_SIZE="$(stat -c %s "$BOOT_COPY_DST" 2>/dev/null || echo 0)"
    if [ "$SRC_SIZE" != "0" ] && [ "$DST_SIZE" = "$SRC_SIZE" ]; then
        echo "boot-copy: local checkpoint already present (${SRC_SIZE} bytes) — skipping"
    else
        echo "boot-copy: copying yue2_3b_bf16.safetensors volume -> local disk (${SRC_SIZE} bytes)..."
        mkdir -p "$(dirname "$BOOT_COPY_DST")"
        if cp "$BOOT_COPY_SRC" "${BOOT_COPY_DST}.partial" && mv "${BOOT_COPY_DST}.partial" "$BOOT_COPY_DST"; then
            echo "boot-copy: checkpoint copied to local disk"
        else
            rm -f "${BOOT_COPY_DST}.partial"
            echo "boot-copy: WARNING: copy failed — continuing with volume-backed weights (v1 behavior)" >&2
        fi
    fi
else
    echo "boot-copy: WARNING: $BOOT_COPY_SRC not found (volume unmounted or checkpoint absent) — continuing with v1 behavior" >&2
fi

# Use libtcmalloc for better memory management
TCMALLOC="$(ldconfig -p | grep -Po "libtcmalloc.so.\d" | head -n 1)"
export LD_PRELOAD="${TCMALLOC}"

# ---------------------------------------------------------------------------
# GPU pre-flight check
# Verify that the GPU is accessible before starting ComfyUI. If PyTorch
# cannot initialize CUDA the worker will never be able to process jobs,
# so we fail fast with an actionable error message.
# ---------------------------------------------------------------------------
echo "worker-comfyui: Checking GPU availability..."
if ! GPU_CHECK=$(python3 -c "
import torch
try:
    torch.cuda.init()
    name = torch.cuda.get_device_name(0)
    cap = torch.cuda.get_device_capability(0)
    # Launch a real kernel. The driver-only calls above succeed even when this
    # PyTorch build has no compiled kernels for the GPU architecture (e.g. an
    # older torch on a newer GPU). Without this, the worker boots, ComfyUI dies
    # on the first GPU op, and it surfaces as the misleading 'server not
    # reachable' error instead of a clear cause here.
    _ = (torch.zeros(8, device='cuda') + 1).sum().item()
    torch.cuda.synchronize()
    print(f'OK: {name} (sm_{cap[0]}{cap[1]}), torch {torch.__version__}, cuda {torch.version.cuda}')
except Exception as e:
    print(f'FAIL: {e}')
    exit(1)
" 2>&1); then
    echo "worker-comfyui: GPU is not available or incompatible with this PyTorch build:"
    echo "worker-comfyui: $GPU_CHECK"
    echo "worker-comfyui: A 'no kernel image is available' error means this torch build"
    echo "worker-comfyui: lacks kernels for this GPU. Otherwise the GPU may not be"
    echo "worker-comfyui: properly initialized — please contact RunPod support."
    exit 1
fi
echo "worker-comfyui: GPU available — $GPU_CHECK"

# Ensure ComfyUI-Manager runs in offline network mode inside the container
comfy-manager-set-mode offline || echo "worker-comfyui - Could not set ComfyUI-Manager network_mode" >&2

echo "worker-comfyui: Starting ComfyUI"

# Allow operators to tweak verbosity; default is DEBUG.
: "${COMFY_LOG_LEVEL:=DEBUG}"

# PID file used by the handler to detect if ComfyUI is still running
COMFY_PID_FILE="/tmp/comfyui.pid"

# Serve the API and don't shutdown the container
if [ "$SERVE_API_LOCALLY" == "true" ]; then
    python -u /comfyui/main.py --disable-auto-launch --disable-metadata --listen --verbose "${COMFY_LOG_LEVEL}" --log-stdout &
    echo $! > "$COMFY_PID_FILE"

    echo "worker-comfyui: Starting RunPod Handler"
    python -u /handler.py --rp_serve_api --rp_api_host=0.0.0.0
else
    python -u /comfyui/main.py --disable-auto-launch --disable-metadata --verbose "${COMFY_LOG_LEVEL}" --log-stdout &
    echo $! > "$COMFY_PID_FILE"

    echo "worker-comfyui: Starting RunPod Handler"
    python -u /handler.py
fi