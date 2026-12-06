#!/usr/bin/env python3
"""Guard marketing-version agreement between Info.plist and Models.swift.

The packaged app reads CFBundleShortVersionString from Resources/Info.plist.
AppVersion.current falls back to a hard-coded string in Models.swift when
Bundle.main has no Info.plist key (for example under `swift test`). Nothing
else checked that those two strings stay equal, so a release bump could leave
the fallback stale. CFBundleVersion is only in Info.plist today, so this
script does not compare a build number.
"""

from __future__ import annotations

import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
INFO_PLIST = ROOT / "Resources" / "Info.plist"
MODELS_SWIFT = ROOT / "Sources" / "LumaShot" / "Models.swift"

FALLBACK_RE = re.compile(
    r'Bundle\.main\.object\(\s*forInfoDictionaryKey:\s*"CFBundleShortVersionString"\s*\)'
    r'\s*as\?\s*String\s*\?\?\s*"([^"]+)"',
    re.MULTILINE,
)


def plist_short_version(text: bytes | str) -> str:
    data = plistlib.loads(text.encode("utf-8") if isinstance(text, str) else text)
    value = data.get("CFBundleShortVersionString")
    if not isinstance(value, str) or not value:
        raise SystemExit(
            f"{INFO_PLIST}: missing or empty CFBundleShortVersionString"
        )
    return value


def models_fallback_version(source: str) -> str:
    match = FALLBACK_RE.search(source)
    if match is None:
        raise SystemExit(
            f"{MODELS_SWIFT}: could not find AppVersion fallback "
            'Bundle.main…CFBundleShortVersionString… ?? "…"'
        )
    return match.group(1)


def check(plist_bytes: bytes, models_source: str, *, plist_label: Path, models_label: Path) -> None:
    plist_version = plist_short_version(plist_bytes)
    fallback_version = models_fallback_version(models_source)
    if plist_version != fallback_version:
        raise SystemExit(
            "App marketing version mismatch:\n"
            f"  {plist_label}: CFBundleShortVersionString = {plist_version!r}\n"
            f"  {models_label}: AppVersion fallback = {fallback_version!r}\n"
            "Bump both together (see CONTRIBUTING.md), or restore them to the same value."
        )


GOOD_PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleShortVersionString</key><string>9.9.9</string>
    <key>CFBundleVersion</key><string>1</string>
</dict></plist>
"""

GOOD_MODELS = '''
enum AppVersion {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "9.9.9"
}
'''

BAD_MODELS_MISMATCH = '''
enum AppVersion {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.1"
}
'''


def self_test() -> None:
    try:
        check(
            GOOD_PLIST.encode("utf-8"),
            BAD_MODELS_MISMATCH,
            plist_label=Path("fixture/Info.plist"),
            models_label=Path("fixture/Models.swift"),
        )
    except SystemExit as error:
        message = str(error)
        if "Info.plist" not in message or "Models.swift" not in message:
            raise SystemExit(f"self-test: mismatch fixture omitted file names: {message}") from error
        if "'9.9.9'" not in message or "'0.0.1'" not in message:
            raise SystemExit(f"self-test: mismatch fixture omitted values: {message}") from error
    else:
        raise SystemExit("self-test: deliberately mismatched versions must fail")

    check(
        GOOD_PLIST.encode("utf-8"),
        GOOD_MODELS,
        plist_label=Path("fixture/Info.plist"),
        models_label=Path("fixture/Models.swift"),
    )
    print(
        "OK: self-test caught a CFBundleShortVersionString / AppVersion "
        "fallback mismatch and accepted matching fixtures."
    )


def check_tree() -> None:
    check(
        INFO_PLIST.read_bytes(),
        MODELS_SWIFT.read_text(encoding="utf-8"),
        plist_label=INFO_PLIST,
        models_label=MODELS_SWIFT,
    )
    plist_version = plist_short_version(INFO_PLIST.read_bytes())
    print(
        f"OK: {INFO_PLIST} CFBundleShortVersionString and "
        f"{MODELS_SWIFT} AppVersion fallback both {plist_version!r}."
    )


def main(argv: list[str]) -> int:
    if len(argv) > 1 and argv[1] == "--self-test":
        self_test()
        check_tree()
        return 0

    if len(argv) > 1:
        raise SystemExit(f"usage: {Path(argv[0]).name} [--self-test]")

    check_tree()
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv))
    except FileNotFoundError as error:
        raise SystemExit(f"missing file: {error.filename}") from error
