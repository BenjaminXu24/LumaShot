#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_ROOT"
TASK_SIGNING_HASH=""
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    source "$TASK_ROOT/scripts/signing-identity.sh"
    TASK_SIGNING_HASH="$(lumashot_resolve_developer_id "$DEVELOPER_ID_APPLICATION")"
fi
if [[ "${1:-}" == "--universal" ]]; then
    swift build -c release --arch arm64 --arch x86_64
    TASK_BINARY="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/LumaShot"
else
    swift build -c release
    TASK_BINARY="$(swift build -c release --show-bin-path)/LumaShot"
fi
TASK_APP="$TASK_ROOT/build/LumaShot.app"
mkdir -p "$TASK_APP/Contents/MacOS" "$TASK_APP/Contents/Resources"
cp "$TASK_BINARY" "$TASK_APP/Contents/MacOS/LumaShot"
cp Resources/Info.plist "$TASK_APP/Contents/Info.plist"
cp LICENSE "$TASK_APP/Contents/Resources/LICENSE.txt"
TASK_OCR_SOURCE="$TASK_ROOT/Sources/LumaShot/OCRModels"
TASK_OCR_DEST="$TASK_APP/Contents/Resources/OCRModels"
TASK_MACOS_SDK="$(xcrun --sdk macosx --show-sdk-version)"
mkdir -p "$TASK_OCR_DEST"
for model in pp_ocrv5_det_960 pp_ocrv5_rec_48x320; do
    if (( ${TASK_MACOS_SDK%%.*} >= 15 )); then
        xcrun coremlcompiler compile "$TASK_OCR_SOURCE/$model.mlpackage" "$TASK_OCR_DEST"
        test -s "$TASK_OCR_DEST/$model.mlmodelc/coremldata.bin"
        test -s "$TASK_OCR_DEST/$model.mlmodelc/weights/weight.bin"
    else
        # Older SDKs cannot compile the macOS 15 model format. A newer
        # runtime can still load the same source resources as SwiftPM.
        ditto "$TASK_OCR_SOURCE/$model.mlpackage" "$TASK_OCR_DEST/$model.mlpackage"
    fi
done
cp "$TASK_OCR_SOURCE"/{characters.json,LICENSE,NOTICE} "$TASK_OCR_DEST/"
swift scripts/generate-icon.swift "$TASK_ROOT/build"
cp build/AppIcon.icns "$TASK_APP/Contents/Resources/AppIcon.icns"
if [[ -n "$TASK_SIGNING_HASH" ]]; then
    # This bundle contains one executable and no nested helpers/frameworks.
    codesign --force --options runtime --timestamp --sign "$TASK_SIGNING_HASH" "$TASK_APP"
else
    codesign --force --deep --sign - "$TASK_APP"
fi
echo "应用已生成：$TASK_APP"
