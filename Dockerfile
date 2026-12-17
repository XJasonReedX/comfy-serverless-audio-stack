# Serverless audio stack: stock worker-comfyui + the audio-output bridge node.
# Base pinned: runpod/worker-comfyui:5.10.0-base (ComfyUI 0.34.0, NO models).
# Verify tag exists on Docker Hub before bumping the pin.
FROM runpod/worker-comfyui:5.10.0-base

# Bridge node so SaveAudio-style outputs are returned by the handler.
COPY custom_nodes/yue2_serverless_bridge /comfyui/custom_nodes/yue2_serverless_bridge
