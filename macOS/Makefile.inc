# Swift links the scanner and removal code directly into a single executable.
APP := .build/npmassacre.app
CORE := .build/native/libnpmassacre.a
SWIFT_FLAGS := --package-path macOS -Xlinker "$(CURDIR)/$(CORE)"

.PHONY: app run-app test-app app-zip dmg
app: $(CORE) .build/AppIcon.icns
	swift build -c release $(SWIFT_FLAGS)
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	install -m 755 macOS/.build/release/MenuBar "$(APP)/Contents/MacOS/npmassacre"
	cp macOS/Info.plist "$(APP)/Contents/"
	cp macOS/Resources/Node.svg .build/AppIcon.icns "$(APP)/Contents/Resources/"
	codesign --force --sign - "$(APP)"

# Blood targets the build machine by default. The app is shared, so target the
# first Apple silicon chip.
$(CORE): export BLOOD_CPU ?= apple-m1
$(CORE): $(wildcard *.blood) package.lock macOS/Makefile.inc
	$(BLOOD) pkg fetch
	mkdir -p .build/native
	$(BLOOD) --frozen build npmassacre --release --opt z --emit staticlib \
		--emit-header .build/native/npmassacre.h -o "$@"

.build/AppIcon.icns: macOS/Icon.swift macOS/Resources/Node.svg
	mkdir -p .build/AppIcon.iconset
	swift macOS/Icon.swift macOS/Resources/Node.svg .build/AppIcon.iconset
	iconutil -c icns .build/AppIcon.iconset -o "$@"

run-app: app
	open "$(APP)"

app-zip: app
	ditto -c -k --keepParent --norsrc "$(APP)" ".build/npmassacre-macos-$(shell uname -m).zip"

dmg: app
	mkdir -p .build/dmg
	ditto "$(APP)" .build/dmg/npmassacre.app
	test -L .build/dmg/Applications || ln -s /Applications .build/dmg/Applications
	hdiutil create -volname npmassacre -srcfolder .build/dmg -format UDZO -ov .build/npmassacre.dmg

test-app: app
	plutil -lint "$(APP)/Contents/Info.plist"
	codesign --verify --strict "$(APP)"
	swift test $(SWIFT_FLAGS)
