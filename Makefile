# IslandCanvas — Theos tweak + Preferences pane
TARGET := iphone:clang:16.5:16.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

# Theos development `make install` only; packaged installs independently refresh
# the three fixed hosts in layout/DEBIAN/postinst on configure (never music apps).
INSTALL_TARGET_PROCESSES = Preferences MediaRemoteUI SpringBoard

ifeq ($(filter $(THEOS_PACKAGE_SCHEME),rootless roothide),)
$(error THEOS_PACKAGE_SCHEME must be rootless or roothide)
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = IslandCanvas
IslandCanvas_FILES = src/Tweak.m src/ICExpandedRuntime.m src/ICExpandedBridge.m src/ICDecorationBridge.m src/ICRecordingDecorations.m src/ICAlbumDecorations.m src/ICVideoBackgroundRuntime.m Shared/ICShared.m Shared/ICDecorations.m Shared/ICRecordingDanceStore.m Shared/ICDecorationMedia.m Shared/ICVideoBackground.m
# Notification-flight runtime; kept in the root tweak, not the prefs subproject.
IslandCanvas_FILES += src/ICNIFHost.S src/ICNIFPortSupport.m src/ICNIFDanmuPath.m src/ICNIFIslandAnimation.m src/ICNIFTrailEffect.m
IslandCanvas_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-nullability-completeness
IslandCanvas_FRAMEWORKS = UIKit Foundation AVFoundation CoreMedia CoreGraphics ImageIO QuartzCore
IslandCanvas_FRAMEWORKS += CoreFoundation
# Recording decoration hooks use the public MobileSubstrate hook ABI directly.
IslandCanvas_LIBRARIES = substrate

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

# Source mounts can expose mode 0644; enforce the control archive's executable
# bit explicitly in BOTH package schemes. This does not execute postinst.
before-package::
	chmod 0755 "$(THEOS_STAGING_DIR)/DEBIAN/postinst"

.PHONY: source-archive
source-archive:
	python3 scripts/source-archive.py ../IslandCanvas-source.zip
