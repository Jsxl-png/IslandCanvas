# IslandCanvas — Theos tweak + Preferences pane
TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

ifeq ($(filter $(THEOS_PACKAGE_SCHEME),rootless roothide),)
$(error THEOS_PACKAGE_SCHEME must be rootless or roothide)
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = IslandCanvas
IslandCanvas_FILES = src/Tweak.m src/ICExpandedRuntime.m src/ICExpandedBridge.m Shared/ICShared.m
IslandCanvas_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-nullability-completeness
IslandCanvas_FRAMEWORKS = UIKit Foundation AVFoundation CoreMedia CoreGraphics ImageIO QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

.PHONY: source-archive
source-archive:
	python3 scripts/source-archive.py ../IslandCanvas-source.zip
