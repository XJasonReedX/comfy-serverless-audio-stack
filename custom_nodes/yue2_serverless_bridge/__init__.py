"""yue2_serverless_bridge: makes AUDIO outputs returnable by runpod worker-comfyui.

Why this exists: runpod-workers/worker-comfyui handler.py only collects the
"images" UI key; core SaveAudio reports under "audio" and is silently dropped.
This node saves audio with ComfyUI's own AudioSaveHelper (FLAC, metadata-free)
and repacks the SavedResult entries under "images" so the stock handler
fetches them via /view like any other output file. No handler fork needed.
Verified against handler.py main (2026-12-17): images branch at ~line 999,
entries read as filename/subfolder/type; "temp" entries skipped, "output" fine.
"""

import folder_paths  # noqa: F401  (ensures ComfyUI env before helper import)
from comfy_api.latest import UI, io  # io.FolderType — NOT exported at top level


class SaveAudioBridge:
    @classmethod
    def INPUT_TYPES(cls):
        return {
            "required": {
                "audio": ("AUDIO",),
                "filename_prefix": (
                    "STRING",
                    {"default": "audio/srvless"},
                ),
            }
        }

    RETURN_TYPES = ()
    OUTPUT_NODE = True
    FUNCTION = "save"
    CATEGORY = "audio/serverless"

    def save(self, audio, filename_prefix):
        results = UI.AudioSaveHelper.save_audio(
            audio,
            filename_prefix=filename_prefix,
            folder_type=io.FolderType.output,
            cls=None,
            format="flac",
            quality="128k",
        )
        entries = []
        for r in results:
            entry = dict(r)
            entry.setdefault("subfolder", "")
            entry.setdefault("type", "output")
            entries.append(entry)
        return {"ui": {"images": entries}}


NODE_CLASS_MAPPINGS = {"SaveAudioBridge": SaveAudioBridge}
NODE_DISPLAY_NAME_MAPPINGS = {
    "SaveAudioBridge": "Save Audio (Serverless Bridge)",
}
