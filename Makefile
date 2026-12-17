VERSION ?= 1.0.0
ARCH    ?= $(shell uname -m)
TARGET  := $(ARCH)-apple-macos12.0
BUILD   := build
APP     := $(BUILD)/RarOpener.app

SWIFTC   ?= swiftc
CXXFLAGS := -O2 -std=c++14 -target $(TARGET)
UNRAR_FLAGS := -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -DRAR_SMP -DRARDLL \
	-Wno-logical-op-parentheses -Wno-switch -Wno-dangling-else

# The library part of vendor/unrar/makefile (OBJECTS + LIB_OBJ).
UNRAR := rar strlist strfn pathfn smallfn global file filefn filcreat archive arcread unicode \
	system crypt crc rawread encname resource match timefn rdwrfn consio options errhnd rarvm \
	secpassword rijndael getbits sha1 sha256 blake2s hash extinfo extract volume list find unpack \
	headers threadpool rs16 cmddata ui largepage filestr scantree dll qopen
OBJECTS := $(UNRAR:%=$(BUILD)/unrar/%.o) $(BUILD)/RarBridge.o
SWIFT   := $(wildcard Sources/*.swift)

.PHONY: all test icon clean
all: $(APP)

$(BUILD)/unrar/%.o: vendor/unrar/%.cpp
	@mkdir -p $(@D)
	$(CXX) $(CXXFLAGS) $(UNRAR_FLAGS) -c $< -o $@

$(BUILD)/RarBridge.o: Sources/RarBridge.cpp Sources/RarBridge.h
	@mkdir -p $(@D)
	$(CXX) $(CXXFLAGS) -Wall -c $< -o $@

$(APP): $(OBJECTS) $(SWIFT) Sources/RarBridge.h $(shell find Resources -type f) Makefile LICENSE
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	$(SWIFTC) -O -swift-version 5 -target $(TARGET) -module-name RarOpener \
		-import-objc-header Sources/RarBridge.h $(SWIFT) $(OBJECTS) -lc++ \
		-o $(APP)/Contents/MacOS/RarOpener
	sed 's/@VERSION@/$(VERSION)/' Resources/Info.plist > $(APP)/Contents/Info.plist
	cp -R Resources/*.lproj Resources/AppIcon.icns LICENSE $(APP)/Contents/Resources/
	codesign --force --sign - $(APP)

test: $(APP)
	python3 tests/run.py $(APP)/Contents/MacOS/RarOpener

icon:
	swift scripts/make-icon.swift Resources/AppIcon.icns

clean:
	rm -rf $(BUILD)
