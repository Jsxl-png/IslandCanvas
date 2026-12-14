#!/bin/sh
set -eu
cd /var/minis/workspace/IslandCanvas-media-continuity
SDK=/tmp/pw-sdk-syntax/iPhoneOS16.5.sdk
HDR=/tmp/pw-private-headers
for arch in arm64 arm64e; do
 echo "SYNTAX $arch"
 clang-16 -target ${arch}-apple-ios16.0 -isysroot "$SDK" -fobjc-arc -fblocks -I"$HDR" -Wno-nullability-completeness -Wno-deprecated-declarations -Wno-unused-parameter -Wall -Werror -fsyntax-only \
 src/Tweak.m src/ICExpandedRuntime.m src/ICExpandedBridge.m src/ICDecorationBridge.m src/ICRecordingDecorations.m src/ICAlbumDecorations.m \
 Shared/ICShared.m Shared/ICDecorations.m Shared/ICDecorationMedia.m \
 prefs/ICRootListController.m prefs/ICExpandedListController.m prefs/ICLibraryController.m prefs/ICDecorationsListController.m prefs/ICDecorationMaterialController.m
 echo "PASS $arch"
done
