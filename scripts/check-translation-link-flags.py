#!/usr/bin/env python3
"""Guard the Translation weak-link flags in Package.swift.

Agents previously passed `-disable-autolink-framework Translation` as driver
flags. swiftc then treated `Translation` as an input file
(`error: unexpected input file: Translation`). The same footgun exists for
`-weak_framework` without `-Xlinker`.

This check fails unless each frontend/linker token is paired correctly.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "Package.swift"

FRONTEND_FLAG = "-disable-autolink-framework"
LINKER_FLAG = "-weak_framework"
FRAMEWORK = "Translation"


def string_literals(source: str) -> list[str]:
    return re.findall(r'"([^"\\]*(?:\\.[^"\\]*)*)"', source)


def require_prefix(tokens: list[str], index: int, prefix: str, message: str) -> None:
    if index == 0 or tokens[index - 1] != prefix:
        raise SystemExit(message)


def check(source: str) -> None:
    tokens = string_literals(source)
    if FRONTEND_FLAG not in tokens:
        raise SystemExit(
            f"Package.swift must disable autolinking for {FRAMEWORK} with "
            f"{FRONTEND_FLAG}. Keep the macOS 14-safe weak-link setup."
        )
    if LINKER_FLAG not in tokens:
        raise SystemExit(
            f"Package.swift must weak-link {FRAMEWORK} with {LINKER_FLAG} "
            "so macOS 14 can launch without Translation.framework."
        )

    for index, token in enumerate(tokens):
        if token == FRONTEND_FLAG:
            require_prefix(
                tokens,
                index,
                "-Xfrontend",
                "Package.swift: pass -disable-autolink-framework through "
                "-Xfrontend (each frontend argument needs its own -Xfrontend). "
                "Driver-style flags make swiftc treat Translation as an input "
                "file (`error: unexpected input file: Translation`).",
            )
            if index + 2 >= len(tokens) or tokens[index + 1] != "-Xfrontend" or tokens[index + 2] != FRAMEWORK:
                raise SystemExit(
                    "Package.swift: -disable-autolink-framework must be followed "
                    "by -Xfrontend, Translation so the framework name is also a "
                    "frontend argument."
                )
        elif token == LINKER_FLAG:
            require_prefix(
                tokens,
                index,
                "-Xlinker",
                "Package.swift: pass -weak_framework through -Xlinker so swiftc "
                "does not parse it as a source file. Use "
                '["-Xlinker", "-weak_framework", "-Xlinker", "Translation"].',
            )
            if index + 2 >= len(tokens) or tokens[index + 1] != "-Xlinker" or tokens[index + 2] != FRAMEWORK:
                raise SystemExit(
                    "Package.swift: -weak_framework must be followed by "
                    "-Xlinker, Translation."
                )

    if "disableTranslationAutolink" not in source or "weakTranslationLink" not in source:
        raise SystemExit(
            "Package.swift must keep disableTranslationAutolink and "
            "weakTranslationLink so executable and test targets share the "
            "Translation link settings."
        )


BAD_DRIVER_FLAGS = '''
let weakTranslationLink: [LinkerSetting] = [
    .unsafeFlags(
        ["-Xlinker", "-weak_framework", "-Xlinker", "Translation"],
        .when(platforms: [.macOS])
    )
]
let disableTranslationAutolink: [SwiftSetting] = [
    .unsafeFlags(
        ["-disable-autolink-framework", "Translation"],
        .when(platforms: [.macOS])
    )
]
'''

BAD_LINKER_FLAGS = '''
let weakTranslationLink: [LinkerSetting] = [
    .unsafeFlags(
        ["-weak_framework", "Translation"],
        .when(platforms: [.macOS])
    )
]
let disableTranslationAutolink: [SwiftSetting] = [
    .unsafeFlags(
        [
            "-Xfrontend", "-disable-autolink-framework",
            "-Xfrontend", "Translation"
        ],
        .when(platforms: [.macOS])
    )
]
'''

GOOD_FRONTEND_FLAGS = '''
let weakTranslationLink: [LinkerSetting] = [
    .unsafeFlags(
        ["-Xlinker", "-weak_framework", "-Xlinker", "Translation"],
        .when(platforms: [.macOS])
    )
]
let disableTranslationAutolink: [SwiftSetting] = [
    .unsafeFlags(
        [
            "-Xfrontend", "-disable-autolink-framework",
            "-Xfrontend", "Translation"
        ],
        .when(platforms: [.macOS])
    )
]
'''


def self_test() -> None:
    try:
        check(BAD_DRIVER_FLAGS)
    except SystemExit as error:
        message = str(error)
        if "-Xfrontend" not in message or "unexpected input file: Translation" not in message:
            raise SystemExit(f"self-test: bad fixture failed with the wrong message: {message}") from error
    else:
        raise SystemExit("self-test: driver-flag fixture must fail")

    try:
        check(BAD_LINKER_FLAGS)
    except SystemExit as error:
        message = str(error)
        if "-Xlinker" not in message or "-weak_framework" not in message:
            raise SystemExit(f"self-test: linker fixture failed with the wrong message: {message}") from error
    else:
        raise SystemExit("self-test: missing -Xlinker fixture must fail")

    check(GOOD_FRONTEND_FLAGS)
    print(
        "OK: self-test caught the driver-flag and missing -Xlinker Translation "
        "mistakes and accepted -Xfrontend / -Xlinker pairing."
    )


def main(argv: list[str]) -> int:
    if len(argv) > 1 and argv[1] == "--self-test":
        self_test()
        check(PACKAGE.read_text(encoding="utf-8"))
        print(f"OK: {PACKAGE} Translation link flags use -Xfrontend / -Xlinker correctly.")
        return 0

    path = Path(argv[1]) if len(argv) > 1 else PACKAGE
    check(path.read_text(encoding="utf-8"))
    print(f"OK: {path} Translation link flags use -Xfrontend / -Xlinker correctly.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv))
    except FileNotFoundError as error:
        raise SystemExit(f"missing file: {error.filename}") from error
