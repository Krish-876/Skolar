"""Fail if the Flutter app would package a .env file.

Server keys live only in backend/.env. Anything in the app bundle can be read
by anyone who has the app, so no .env file may ever be an asset.

    python check_no_env_assets.py pubspec.yaml            # declared assets
    python check_no_env_assets.py --bundle build/flutter_assets   # built files
"""

import argparse
import sys
from pathlib import Path, PurePosixPath

import yaml


def is_env_file(path: str) -> bool:
    """.env, .env.<anything> and <anything>.env, in any folder."""
    name = PurePosixPath(path.replace("\\", "/")).name.lower()
    return name == ".env" or name.startswith(".env.") or name.endswith(".env")


def declared_assets(pubspec: Path) -> list[str]:
    """Every file or folder pubspec.yaml lists under flutter.assets or fonts."""
    flutter = yaml.safe_load(pubspec.read_text(encoding="utf-8-sig")).get("flutter") or {}
    entries = [e["path"] if isinstance(e, dict) else e for e in flutter.get("assets") or []]
    for family in flutter.get("fonts") or []:
        entries += [font["asset"] for font in family.get("fonts") or []]
    return entries


def bundled_files(bundle: Path) -> list[str]:
    files = [p.relative_to(bundle).as_posix() for p in bundle.rglob("*") if p.is_file()]
    if not files:
        # A missing or empty bundle would otherwise pass without checking anything.
        sys.exit(f"::error::No built assets found in {bundle}. Run `flutter build bundle` first.")
    return files


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("pubspec", nargs="?", type=Path)
    parser.add_argument("--bundle", type=Path)
    args = parser.parse_args()
    if not args.pubspec and not args.bundle:
        parser.error("give a pubspec.yaml, --bundle, or both")

    found = []
    if args.pubspec:
        found += [f"{args.pubspec} lists {a}" for a in declared_assets(args.pubspec) if is_env_file(a)]
    if args.bundle:
        found += [f"{args.bundle} contains {f}" for f in bundled_files(args.bundle) if is_env_file(f)]

    for problem in found:
        print(f"::error::{problem}. Flutter must never package a .env file; keys belong in backend/.env.")
    if found:
        sys.exit(1)
    print("No .env file in the Flutter assets.")


if __name__ == "__main__":
    main()
