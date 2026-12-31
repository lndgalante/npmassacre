# Swift links the scanner and removal code directly into a single executable.
APP := .build/npmassacre.app
CORE := .build/native/libnpmassacre.a
SWIFT_FLAGS := --package-path macOS -Xlinker "$(CURDIR)/$(CORE)"

.PHONY: app run-app test-app app-zip
app: $(CORE) .build/AppIcon.icns
	swift build -c release $(SWIFT_FLAGS)
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	install -m 755 macOS/.build/release/MenuBar "$(APP)/Contents/MacOS/npmassacre"
	cp macOS/Info.plist "$(APP)/Contents/"
	cp macOS/Resources/Node.svg .build/AppIcon.icns "$(APP)/Contents/Resources/"
	codesign --force --sign - "$(APP)"

$(CORE): $(wildcard *.blood) package.lock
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

test-app: app
	plutil -lint "$(APP)/Contents/Info.plist"
	codesign --verify --strict "$(APP)"
	swift test $(SWIFT_FLAGS)
