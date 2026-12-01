#!/usr/bin/env python3
"""Generate the installable NixOS configuration before resolving its inputs."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess


DESKTOPS = {
    "minimal": (),
    "kde": ("audio", "kde"),
    "gnome": ("audio", "gnome"),
    "plasmamobile": ("audio", "plasmamobile"),
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("desktop", choices=DESKTOPS)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--configuration", choices=("flake", "configuration.nix"), default="flake")
    args = parser.parse_args()
    username = os.environ.get("ROOTFS_USERNAME") or "username"
    hostname = os.environ.get("ROOTFS_HOSTNAME") or "nixos"
    bsp_repository = os.environ.get("BSP_REPOSITORY") or "PickaxeHit/linux-zhiyu"
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+", bsp_repository) or bsp_repository.split("/", 1)[1] in (".", ".."):
        parser.error("invalid BSP repository (use owner/repo)")
    if not re.fullmatch(r"[a-z_][a-z0-9_-]{0,31}", username) or username == "root":
        parser.error("invalid initial username")
    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", hostname):
        parser.error("invalid hostname")

    repo = Path(__file__).resolve().parents[1]
    cache_url = subprocess.check_output(
        [repo / "scripts/bsp-source.sh", "nixos"], text=True
    ).strip()
    key = os.environ.get("ZHIYU_BSP_CACHE_PUBLIC_KEY", "").strip()
    if key and not re.fullmatch(r"[A-Za-z0-9_.-]+:[A-Za-z0-9+/]{43}=", key):
        parser.error("invalid BSP cache public key")
    if os.environ.get("BSP_PACKAGE_SOURCE") == "gitlab" and not key:
        parser.error("GitLab binary cache requires ZHIYU_BSP_CACHE_PUBLIC_KEY")
    cache = (
        f"  nix.settings.extra-substituters = [ {json.dumps(cache_url)} ];\n"
        f"  nix.settings.extra-trusted-public-keys = [ {json.dumps(key)} ];\n"
        if key else ""
    )
    templates = repo / "templates/nixos"
    config = args.directory / "config"
    config.mkdir()
    desktop = "".join(
        (templates / "desktops" / f"{name}.nix.inc").read_text()
        for name in DESKTOPS[args.desktop]
    ).rstrip()
    body = (templates / "configuration.nix.in").read_text()
    body = body.replace("@USERNAME@", json.dumps(username))
    body = body.replace("@HOSTNAME@", json.dumps(hostname))
    body = body.replace("@BSP_CACHE@\n", cache)
    body = body.replace("@DESKTOP@\n", desktop + "\n" if desktop else "")
    (config / "configuration.nix").write_text(body)
    flake = (templates / "flake.nix.in").read_text().replace("@HOSTNAME@", json.dumps(hostname))
    flake = flake.replace("@BSP_URL@", json.dumps(f"github:{bsp_repository}/main"))
    (config / "flake.nix").write_text(flake)
    for name in ("build.nix", "deployment.nix"):
        shutil.copyfile(templates / name, args.directory / name)
    (args.directory / "settings.json").write_text(
        json.dumps({
            "desktop": args.desktop,
            "configuration": args.configuration,
            "username": username,
            "hostname": hostname,
            "bsp_repository": bsp_repository,
        }) + "\n"
    )


if __name__ == "__main__":
    main()
