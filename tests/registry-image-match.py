#!/usr/bin/env python3
"""Require registry content to be identical to a locally tested image.

Buildx's local export digest and GHCR's canonical registry-manifest digest need
not match. Compare the properties that define the tested artifact instead:
architecture, OS, ordered uncompressed layers, labels and execution config.
"""

import json
import sys


def _required(mapping, key, where):
    if key not in mapping:
        raise ValueError(f"missing {key!r} in {where}")
    return mapping[key]


def compare(local_input, registry_input):
    """Raise ValueError on any semantic difference between the two images."""
    if isinstance(local_input, list):
        if len(local_input) != 1:
            raise ValueError("docker image inspect must describe exactly one image")
        local_input = local_input[0]

    local_config = _required(local_input, "Config", "local image")
    registry_config = _required(registry_input, "config", "registry image")

    # (name, local, registry, must be non-empty). User is the exception: an
    # empty user (the root default) on both sides is a genuine match, but a
    # user set on only one side still differs. Env and exposed ports must be
    # present: this image always sets both, and Env carries security-relevant
    # defaults (e.g. SCRAMBLE_ON_START), so a registry image that drops or
    # flips them must not pass as the tested image.
    comparisons = [
        ("architecture", local_input.get("Architecture"), registry_input.get("architecture"), True),
        ("os", local_input.get("Os"), registry_input.get("os"), True),
        ("entrypoint", local_config.get("Entrypoint"), registry_config.get("Entrypoint"), True),
        ("cmd", local_config.get("Cmd"), registry_config.get("Cmd"), True),
        ("working directory", local_config.get("WorkingDir"), registry_config.get("WorkingDir"), True),
        ("environment", local_config.get("Env"), registry_config.get("Env"), True),
        ("exposed ports", local_config.get("ExposedPorts") or {}, registry_config.get("ExposedPorts") or {}, True),
        ("user", local_config.get("User") or "", registry_config.get("User") or "", False),
        ("labels", local_config.get("Labels") or {}, registry_config.get("Labels") or {}, True),
        ("volumes", local_config.get("Volumes") or {}, registry_config.get("Volumes") or {}, True),
        (
            "ordered uncompressed layers",
            _required(_required(local_input, "RootFS", "local image"), "Layers", "local rootfs"),
            _required(_required(registry_input, "rootfs", "registry image"), "diff_ids", "registry rootfs"),
            True,
        ),
    ]
    for name, local, registry, required in comparisons:
        if required and (not local or not registry):
            raise ValueError(f"missing/empty {name} on one side: local={local!r}, registry={registry!r}")
        if local != registry:
            raise ValueError(f"{name} differs: local={local!r}, registry={registry!r}")


def main():
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} TESTED-IMAGE-INSPECT.json REGISTRY-IMAGE.json", file=sys.stderr)
        return 2
    try:
        with open(sys.argv[1]) as f:
            local = json.load(f)
        with open(sys.argv[2]) as f:
            registry = json.load(f)
        compare(local, registry)
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as exc:
        print(f"registry content does not match the tested image: {exc}", file=sys.stderr)
        return 1
    print("registry content matches the tested image (architecture, OS, layers, labels, execution config)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
