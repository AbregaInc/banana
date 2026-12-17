import argparse
from hashlib import sha1, sha256
from io import BytesIO
import json
from pathlib import Path
import sys
import tarfile
from tempfile import TemporaryDirectory

from mage import GUI_DIGEST

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "voice/local"))
from weights import blocks, get

DEXTER_REVISION = "959f53a545d23359ad28ee374ba9b7fcd1718692"
DEXTER_ARCHIVE = "0d75b64456c06fb8e465d9c90a840b7c1869eb41fb79bd5baecbb7e61952e255"
MAGE_REVISION = "ebe8581c2b28581ee204e94685b23dc5f65b3437"

MODELS = {
    "dexter": ("SteelmanLabs/Dexter-1-0.8B", "145b45ae6225c1623f0da38c93705b7cb0a6a4c6"),
    "holo": ("mlx-community/Holo-3.1-0.8B-8bit", "1976fb7796bd6ffeb8aa71a79e027e0e68bda467"),
    "holo4b": ("mlx-community/Holo-3.1-4B-4bit", "b79efbfe5db32622566c0ead6ed6eaae5bcac322"),
    "mage": ("pratikgx/Mage-VL-Cowork-MLX-4bit", "97e4f26e5febf74eccdf42c651d67dadc95f588a"),
    "qwen": ("mlx-community/Qwen3.5-4B-4bit", "0e7ffd5c629ef7719d4cbc04069232580bfa9d9c"),
}


def fetch_file(base, folder, record):
    name = record["rfilename"]
    if Path(name).is_absolute() or ".." in Path(name).parts:
        raise ValueError("Unexpected file name")
    size = record["size"]
    if "lfs" in record:
        digest, expected = sha256(), record["lfs"]["sha256"]
    else:
        digest, expected = sha1(f"blob {size}\0".encode()), record["blobId"]
    path = folder / name
    path.parent.mkdir(exist_ok=True, parents=True)
    if path.exists():
        with path.open("rb") as stream:
            for data in iter(lambda: stream.read(1024**2), b""):
                digest.update(data)
        if digest.hexdigest() != expected:
            raise ValueError(f"Unexpected local file {name}")
        return
    with TemporaryDirectory(dir=path.parent) as tmp:
        staged = Path(tmp) / "part"
        url = base + name
        with staged.open("wb") as stream:
            for data in (blocks(url, size, 8) if size > 32 * 1024**2 else [get(url)]):
                stream.write(data)
                digest.update(data)
        if digest.hexdigest() != expected or staged.stat().st_size != size:
            raise ValueError(f"Unexpected contents of {name}")
        staged.rename(path)


def runtime(model, root):
    if model == "mage":
        source = get(f"https://raw.githubusercontent.com/microsoft/Mage/{MAGE_REVISION}/"
                     "mage_vl_cowork/osworld_eval/mm_agents/mage_gui_agent.py")
        if sha256(source).hexdigest() != GUI_DIGEST:
            raise ValueError("Unexpected Mage GUI prompt")
        (root / "mage-gui.txt").write_bytes(source)
    if model == "dexter":
        data = get(f"https://codeload.github.com/Steelman-Labs/dexter/tar.gz/{DEXTER_REVISION}")
        if sha256(data).hexdigest() != DEXTER_ARCHIVE:
            raise ValueError("Unexpected Dexter source")
        with tarfile.open(fileobj=BytesIO(data)) as archive:
            for item in archive:
                parts = Path(item.name).parts
                if (item.isfile() and item.name.endswith(".py") and parts[0] == f"dexter-{DEXTER_REVISION}"
                        and parts[1:3] in (("server", "src"), ("interfaces", "src"))):
                    archive.extract(item, path=root, filter="data")


def fetch(model, folder):
    repo, revision = MODELS[model]
    metadata = json.loads(get(f"https://huggingface.co/api/models/{repo}/revision/{revision}?blobs=true"))
    if metadata["sha"] != revision:
        raise ValueError("Revision mismatch")
    for item in metadata["siblings"]:
        if item["rfilename"].endswith((".txt", ".jinja", ".safetensors", ".json")):
            fetch_file(f"https://huggingface.co/{repo}/resolve/{revision}/", folder, item)
    runtime(model, folder.parent)
    print(model, "verified", revision, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("models", nargs="+", choices=MODELS)
    args = parser.parse_args()
    for model in args.models:
        fetch(model, args.folder / model)
