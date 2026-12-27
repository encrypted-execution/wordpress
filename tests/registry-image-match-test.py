#!/usr/bin/env python3
"""Positive and adversarial controls for registry-image-match.py."""

import copy
import importlib.util
import json
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("registry_image_match", HERE / "registry-image-match.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

LAYER = "sha256:" + "ab" * 32
LAYER_2 = "sha256:" + "cd" * 32
CONFIG = {
    "Entrypoint": ["docker-ee-wordpress-entrypoint"],
    "Cmd": ["apache2-foreground"],
    "WorkingDir": "/var/www/html",
    "Env": [
        "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        "SCRAMBLE_ON_START=true",
        "SCRAMBLE_FACTORS=all",
    ],
    "ExposedPorts": {"80/tcp": {}},
    "User": "",
    "Volumes": {"/var/www/html": {}},
    "Labels": {
        "org.opencontainers.image.source": "https://github.com/encrypted-execution/wordpress",
        "org.opencontainers.image.base.digest": "sha256:" + "12" * 32,
    },
}
LOCAL = [{
    "Architecture": "arm64",
    "Os": "linux",
    "Config": CONFIG,
    "RootFS": {"Layers": [LAYER, LAYER_2]},
}]
# GHCR returns a different shape (and may assign a different manifest digest);
# the semantic content is nevertheless exactly the tested image.
REGISTRY = {
    "architecture": "arm64",
    "os": "linux",
    "config": CONFIG,
    "rootfs": {"diff_ids": [LAYER, LAYER_2]},
}

module.compare(copy.deepcopy(LOCAL), copy.deepcopy(REGISTRY))
print("PASS: identical tested and registry representations are accepted")

cases = []
for name, path in [
    ("layer content", ("RootFS", "Layers")),
    ("architecture", ("Architecture",)),
    ("OS", ("Os",)),
    ("rootfs itself", ("RootFS",)),
]:
    changed = copy.deepcopy(LOCAL)
    item = changed[0]
    for key in path[:-1]:
        item = item[key]
    if name == "rootfs itself":
        item.pop(path[-1])
        cases.append((name, changed, REGISTRY))
    else:
        item[path[-1]] = [] if name == "layer content" else "unexpected"
        cases.append((name, changed, REGISTRY))
for name, key in [("labels", "Labels"), ("entrypoint", "Entrypoint")]:
    changed = copy.deepcopy(REGISTRY)
    changed["config"][key] = "unexpected"
    cases.append((name, LOCAL, changed))
changed = copy.deepcopy(REGISTRY)
changed["rootfs"]["diff_ids"] = []
cases.append(("empty registry layers", LOCAL, changed))
changed = copy.deepcopy(REGISTRY)
changed["rootfs"]["diff_ids"].reverse()
cases.append(("layer order", LOCAL, changed))
changed = copy.deepcopy(REGISTRY)
del changed["rootfs"]["diff_ids"]
cases.append(("missing layer evidence", LOCAL, changed))
changed = copy.deepcopy(LOCAL)
del changed[0]["RootFS"]["Layers"]
cases.append(("missing tested layer evidence", changed, REGISTRY))
# The security-relevant case: same layers/labels/entrypoint, but the registry
# image's environment turns scrambling off. That must not pass as identical.
changed = copy.deepcopy(REGISTRY)
changed["config"]["Env"] = [
    "SCRAMBLE_ON_START=false" if item == "SCRAMBLE_ON_START=true" else item
    for item in changed["config"]["Env"]
]
cases.append(("environment SCRAMBLE_ON_START flip", LOCAL, changed))
changed = copy.deepcopy(REGISTRY)
del changed["config"]["Env"]
cases.append(("missing registry environment", LOCAL, changed))
changed = copy.deepcopy(REGISTRY)
changed["config"]["ExposedPorts"] = {"8080/tcp": {}}
cases.append(("exposed ports", LOCAL, changed))
changed = copy.deepcopy(REGISTRY)
changed["config"]["User"] = "www-data"
cases.append(("user", LOCAL, changed))

for name, local, registry in cases:
    try:
        module.compare(copy.deepcopy(local), copy.deepcopy(registry))
    except ValueError:
        print(f"PASS: {name} is rejected")
    else:
        raise SystemExit(f"FAIL: {name} was accepted as identical")

# Exercise the real command line and error code, not just the importable helper.
with tempfile.TemporaryDirectory() as tmp:
    tmp = Path(tmp)
    local_file = tmp / "local.json"
    remote_file = tmp / "remote.json"
    local_file.write_text(json.dumps(LOCAL))
    remote_file.write_text(json.dumps(REGISTRY))
    result = subprocess.run(
        ["python3", str(HERE / "registry-image-match.py"), str(local_file), str(remote_file)],
        capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stderr
    changed = copy.deepcopy(REGISTRY)
    changed["config"]["Labels"]["org.opencontainers.image.source"] = "tampered"
    remote_file.write_text(json.dumps(changed))
    result = subprocess.run(
        ["python3", str(HERE / "registry-image-match.py"), str(local_file), str(remote_file)],
        capture_output=True, text=True,
    )
    assert result.returncode == 1, "tampered registry label returned exit 0"
print("PASS: CLI returns 0 for equivalent images and 1 for tampered images")
print("RESULT: registry equivalence 17 checks passed")
