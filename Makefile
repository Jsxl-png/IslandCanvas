# IslandCanvas — Theos tweak + Preferences pane
TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = IslandCanvas
IslandCanvas_FILES = src/Tweak.m Shared/ICShared.m
IslandCanvas_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-nullability-completeness
IslandCanvas_FRAMEWORKS = UIKit Foundation AVFoundation ImageIO QuartzCore
IslandCanvas_PRIVATE_FRAMEWORKS = SpringBoardServices
IslandCanvas_LDFLAGS = -F$(THEOS_VENDOR_LIBRARY_PATH) -framework CydiaSubstrate

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS)/makefiles/aggregate.mk

after-stage::
	$(ECHO_NOTHING)mkdir -p "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries"$(ECHO_END)
	$(ECHO_NOTHING)cp IslandCanvas.plist "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/IslandCanvas.plist"$(ECHO_END)
