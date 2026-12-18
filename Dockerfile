# Serverless audio stack v8: stock worker-comfyui + the audio-output bridge node
# + ComfyUI bumped to the version whose core has the YuE2 music nodes
# + LICENSE-CLEAN BOOT-COPY start path (v8).
# Base pinned: runpod/worker-comfyui:5.10.0-base (ComfyUI 0.34.0, NO models).
#
# WHY the bump: worker-comfyui 5.x pins ComfyUI 0.34.0, but the core
# YuE2GenerateMusic / YuE2GenerateABC / EmptyYuE2LatentAudio / VAEDecodeAudio
# music chain only exists in newer ComfyUI (verified live: 0.34.0 rejects
# YuE2GenerateMusic with missing_node_type; local stack = 0.43.2 and works).
# The exact commit is G0-verified: 423cbd2 exists upstream and is our local
# proven version. Deps are installed into /opt/venv (the launch venv),
# mirroring the base image's own install pattern; transformers<5 and
# huggingface-hub<1 constraints mirror the base Dockerfile. Build-time
# quick-test exercises the full import graph on CPU.
FROM runpod/worker-comfyui:5.10.0-base

# Bridge node is copied AFTER the ComfyUI bump below (the bump's cleanup
# wipes /comfyui, which would delete anything copied before it).
# Bump ComfyUI core to 423cbd2 (v0.43.2) keeping the image's models/ dir.
RUN git clone https://github.com/comfyanonymous/ComfyUI /tmp/cui \
 && cd /tmp/cui && git fetch origin 423cbd20511becb1f16122ab518e92e58bfa03d9 \
 && git checkout 423cbd20511becb1f16122ab518e92e58bfa03d9 \
 && rm -rf /tmp/cui/.git \
 && mv /comfyui/models /tmp/cui/models \
 && find /comfyui -mindepth 1 -maxdepth 1 -exec rm -rf {} + \
 && cp -a /tmp/cui/. /comfyui/ \
 && rm -rf /tmp/cui \
 && cd /comfyui \
 && /opt/venv/bin/python -m pip install --no-cache-dir -r /comfyui/requirements.txt \
      "transformers>=4.50.3,<5" "huggingface-hub<1.0" \
 && timeout 300 /opt/venv/bin/python main.py --quick-test-for-ci --cpu \
 && echo COMFYUI_BUMP_OK

# Restore the volume model-paths file the bump's cleanup wiped (it points
# ComfyUI at the network volume: base_path /runpod-volume, checkpoints under
# models/checkpoints/). Worker start.sh expects it at /comfyui/.
COPY extra_model_paths.yaml /comfyui/extra_model_paths.yaml
COPY custom_nodes/yue2_serverless_bridge /comfyui/custom_nodes/yue2_serverless_bridge

# v7: storage-offload handler (patched against the EXACT base-image handler,
# runpod-workers 5.10.0). When AUDIO_OFFLOAD_DIR is set the handler copies
# every output file into that dir (the network volume) and returns a small
# path entry — no 20 MB inline base64 ceiling. Pull side: runpod volume
# download --global (API key only). Upstream source: tag 5.10.0 handler.py.
COPY handler.py /handler.py

# v8 LICENSE-CLEAN BOOT-COPY: override the base image's /start.sh with the
# EXACT upstream 5.10.0 src/start.sh plus a boot-copy block. The YuE2 3B
# checkpoint is CC BY-NC 4.0 (no public redistribution), so it stays on the
# network volume; the start script copies it to /comfyui/models/checkpoints/
# BEFORE ComfyUI launches (local dir is scanned first, so the local copy
# wins). Volume absent / copy failure => warning + continue (v1 behavior).
COPY start.sh /start.sh
RUN chmod +x /start.sh
