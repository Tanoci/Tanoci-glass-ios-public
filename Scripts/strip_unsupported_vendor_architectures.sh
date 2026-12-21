#!/bin/sh
set -eu

# SpeexKit ships an arm64e slice built with an older iOS SDK. App Store
# validation requires arm64e slices to be built with the current SDK, so keep
# the supported arm64 slice and remove arm64e from the embedded device binary.
if [ "${PLATFORM_NAME:-}" != "iphoneos" ]; then
  exit 0
fi

framework="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/SpeexKit.framework"
binary="${framework}/SpeexKit"
[ -f "$binary" ] || exit 0

architectures="$(/usr/bin/lipo -archs "$binary")"
case " $architectures " in
  *" arm64e "*) ;;
  *) exit 0 ;;
esac

case " $architectures " in
  *" arm64 "*) ;;
  *) echo "error: SpeexKit has arm64e but no arm64 slice; refusing to alter the framework." >&2; exit 1 ;;
esac

temporary_binary="${binary}.arm64-only"
trap 'rm -f "$temporary_binary"' EXIT
/usr/bin/lipo "$binary" -thin arm64 -output "$temporary_binary"
/bin/mv "$temporary_binary" "$binary"

# Copy Files signs the vendor framework before this phase. Re-sign after
# changing the Mach-O payload so the embedded framework remains valid.
if [ "${CODE_SIGNING_ALLOWED:-NO}" = "YES" ] &&
   [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] &&
   [ "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]; then
  /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$framework"
fi

echo "SpeexKit architectures after filtering: $(/usr/bin/lipo -archs "$binary")"
