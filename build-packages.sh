#!/bin/sh
# Use official Theos for rootless and the RootHide fork for roothide.
set -eu
cd "$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
if [ "$#" -eq 0 ]; then set -- rootless roothide; fi
select_theos() {
    case "$1" in
        rootless) selected_theos=${THEOS_ROOTLESS:-${THEOS:-}} ;;
        roothide) selected_theos=${THEOS_ROOTHIDE:-${THEOS:-}} ;;
        *) printf 'Unsupported scheme: %s\n' "$1" >&2; exit 2 ;;
    esac
    test -n "$selected_theos" || { printf 'Set THEOS for %s\n' "$1" >&2; exit 2; }
    test -f "$selected_theos/makefiles/common.mk"
    test -f "$selected_theos/sdks/iPhoneOS16.5.sdk/SDKSettings.plist"
    if [ ! -d "$selected_theos/vendor/mod/$1" ] && [ ! -d "$selected_theos/mod/$1" ]; then
        printf 'Theos lacks %s scheme: %s\n' "$1" "$selected_theos" >&2
        exit 2
    fi
}
for scheme do select_theos "$scheme"; done
for scheme do
    select_theos "$scheme"
    THEOS="$selected_theos" make clean FINALPACKAGE=1 THEOS_PACKAGE_SCHEME="$scheme" TARGET=iphone:clang:16.5:15.0
    THEOS="$selected_theos" make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME="$scheme" TARGET=iphone:clang:16.5:15.0
    printf 'Finished %s. Packages: %s/packages/\n' "$scheme" "$PWD"
done
