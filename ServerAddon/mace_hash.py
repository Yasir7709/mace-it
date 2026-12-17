# Route for the Mace ComfyUI add-on (next to /mace/delete): GET /mace/hash?folder=checkpoints&file=<name>
# Returns {"sha256": "<hex>"}; computed once per file and cached next to the add-on.
# Used by "Find best settings" to find the exact Civitai version (✓ Verified).
import hashlib, json, os
import folder_paths
from aiohttp import web
from server import PromptServer

_CACHE = os.path.join(os.path.dirname(__file__), "mace_hash_cache.json")

def _load():
    try:
        with open(_CACHE) as f:
            return json.load(f)
    except Exception:
        return {}

@PromptServer.instance.routes.get("/mace/hash")
async def mace_hash(request):
    folder = request.query.get("folder", "checkpoints")
    name = request.query.get("file", "")
    path = folder_paths.get_full_path(folder, name)
    if not path or not os.path.isfile(path):
        return web.json_response({"error": "not found"}, status=404)
    cache = _load()
    key = f"{path}|{os.path.getsize(path)}|{int(os.path.getmtime(path))}"
    if key not in cache:
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
                h.update(chunk)
        cache[key] = h.hexdigest()
        with open(_CACHE, "w") as f:
            json.dump(cache, f)
    return web.json_response({"sha256": cache[key]})
