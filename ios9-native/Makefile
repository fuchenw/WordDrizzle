ARCHS = arm64
TARGET = iphone:clang:latest:9.0
# iOS 9 dpkg may not have xz/lzma decompression tools.
THEOS_PLATFORM_DEB_COMPRESSION_TYPE = gzip

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = WordDrizzle
WordDrizzle_FILES = Sources/main.m Sources/AppDelegate.m Sources/WDStorage.m Sources/WDLearningStore.m \
    Sources/WDBookshelfViewController.m Sources/WDTextLayout.m \
    Sources/WDGlossLayoutManager.m Sources/WDReaderViewController.m Sources/WDBenchLogger.m \
    Sources/WDVocabViewController.m Sources/WDExchange.m Sources/WDV3Exchange.m \
    Sources/WDSettingsViewController.m Sources/WDSettingsExchange.m \
    Sources/WDBookInbox.m Sources/WDBookImporter.m Sources/WDBookImportContent.m Sources/WDZipArchive.m \
    Sources/WDBookMedia.m Sources/WDImagePreviewViewController.m Sources/WDOfflineSpeech.m Sources/WDReaderNavigator.m Sources/WDStatsViewController.m \
    Sources/WDWiFiTransferInbox.m Sources/WDWiFiTransferServer.m \
    Sources/WDDictionaryUI.m
WordDrizzle_FRAMEWORKS = Foundation UIKit CoreGraphics ImageIO AVFoundation QuartzCore
WordDrizzle_LIBRARIES = sqlite3 z
WordDrizzle_CFLAGS = -fobjc-arc
WordDrizzle_RESOURCE_DIRS = Resources
WordDrizzle_INSTALL_PATH = /Applications

include $(THEOS_MAKE_PATH)/application.mk
