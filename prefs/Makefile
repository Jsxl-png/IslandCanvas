TARGET := iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = IslandCanvasPrefs
IslandCanvasPrefs_RESOURCE_DIRS = Resources
IslandCanvasPrefs_FILES = ICRootListController.m ICExpandedListController.m ICLibraryController.m ICDecorationsListController.m ICDecorationMaterialController.m ICVideoBackgroundController.m ICNotificationFlightListController.m ../Shared/ICShared.m ../Shared/ICDecorations.m ../Shared/ICRecordingDanceStore.m ../Shared/ICDecorationMedia.m ../Shared/ICVideoBackground.m
IslandCanvasPrefs_INSTALL_PATH = /Library/PreferenceBundles
IslandCanvasPrefs_FRAMEWORKS = UIKit Foundation PhotosUI UniformTypeIdentifiers AVFoundation AVKit CoreMedia CoreGraphics ImageIO QuartzCore
IslandCanvasPrefs_PRIVATE_FRAMEWORKS = Preferences
IslandCanvasPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-nullability-completeness -I$(THEOS)/vendor/include
IslandCanvasPrefs_LDFLAGS = -F$(THEOS_SDK_PATH)/System/Library/PrivateFrameworks
IslandCanvasPrefs_INFO_PLIST = Resources/Info.plist

include $(THEOS_MAKE_PATH)/bundle.mk
