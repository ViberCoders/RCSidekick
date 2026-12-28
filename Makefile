TARGET := iphone:clang:16.5:15.0
# arm64 only (A9-A11): the Linux toolchain can't build arm64e that current iOS loads.
# On a Mac with Xcode, use: make ARCHS="arm64 arm64e"
ARCHS ?= arm64
INSTALL_TARGET_PROCESSES = SpringBoard
THEOS_PACKAGE_SCHEME = rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = RCSidekick FullShot
RCSidekick_FILES = Tweak.m
RCSidekick_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
RCSidekick_FRAMEWORKS = UIKit MobileCoreServices
FullShot_FILES = FullShot.m
FullShot_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
FullShot_FRAMEWORKS = UIKit CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
