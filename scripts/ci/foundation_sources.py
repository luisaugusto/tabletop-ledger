"""Validate the fast Swift source manifest and emit one file path per line."""
import json
import re
import sys
from pathlib import Path

MANIFEST = Path("Tests/FoundationSources.json")
REQUIRED = {
    "model-tests": {"GameJournal/Models.swift", "Tests/main.swift"},
    "store-tests": {"GameJournal/Models.swift", "GameJournal/Store.swift", "Tests/StoreTests.swift"},
}
SOURCE = re.compile(r"(?:GameJournal|Tests)/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+[.]swift", re.ASCII)


def regular_file(root, path):
    target = root
    for part in path.parts:
        target /= part
        if target.is_symlink():
            return False
    return target.is_file()


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate suite key")
        result[key] = value
    return result


def read_suites(root):
    if not regular_file(root, MANIFEST) or (root / MANIFEST).stat().st_size > 16384:
        raise ValueError("expected a regular test manifest of at most 16 KiB")
    data = json.loads((root / MANIFEST).read_text(encoding="utf-8"), object_pairs_hook=unique_keys)
    if not isinstance(data, dict) or set(data) != REQUIRED.keys():
        raise ValueError("expected exactly model-tests and store-tests")
    for suite, paths in data.items():
        if not isinstance(paths, list) or not 1 <= len(paths) <= 128:
            raise ValueError(f"{suite}: expected a nonempty list of Swift source paths")
        for path in paths:
            if not isinstance(path, str) or len(path) > 200 or not SOURCE.fullmatch(path):
                raise ValueError(f"{suite}: only relative Swift source paths are allowed")
            if path.startswith(("Tests/iOS/", "Tests/iOSUI/")) or not regular_file(root, Path(path)):
                raise ValueError(f"{suite}: expected existing regular Foundation source files")
        if len(set(paths)) != len(paths) or not REQUIRED[suite].issubset(paths):
            raise ValueError(f"{suite}: missing required files or contains duplicates")
    return data


if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in REQUIRED:
        sys.exit("Specify model-tests or store-tests")
    try:
        print(*read_suites(Path.cwd())[sys.argv[1]], sep="\n")
    except (ValueError, OSError) as error:
        sys.exit(f"Invalid Foundation test manifest: {error}")
