TARGET := iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = IslandCanvasPrefs
IslandCanvasPrefs_FILES = ICRootListController.m ICLibraryController.m ICDecorationsListController.m ICDecorationMaterialController.m ../Shared/ICShared.m ../Shared/ICDecorations.m ../Shared/ICDecorationMedia.m
IslandCanvasPrefs_INSTALL_PATH = /Library/PreferenceBundles
IslandCanvasPrefs_FRAMEWORKS = UIKit Foundation PhotosUI UniformTypeIdentifiers AVFoundation CoreMedia CoreGraphics ImageIO QuartzCore
IslandCanvasPrefs_PRIVATE_FRAMEWORKS = Preferences
IslandCanvasPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-nullability-completeness -I$(THEOS)/vendor/include
IslandCanvasPrefs_LDFLAGS = -F$(THEOS_SDK_PATH)/System/Library/PrivateFrameworks
IslandCanvasPrefs_INFO_PLIST = Resources/Info.plist

include $(THEOS_MAKE_PATH)/bundle.mk

# beta16 retires the independent expanded right-waveform pane. Keep its source
# resource for historical tests, but remove even a stale copy after staging.
# Theos instance/bundle.mk stages at THEOS_STAGING_DIR + INSTALL_PATH; its
# after-<instance>-stage hook runs after the bundle copy in either scheme.
after-IslandCanvasPrefs-stage::
	rm -f "$(THEOS_STAGING_DIR)$(IslandCanvasPrefs_INSTALL_PATH)/IslandCanvasPrefs.bundle/Expanded.plist"
