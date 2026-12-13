PREFIX ?= /Applications
APP := Rift.app
STAGE := .build/$(APP)
SIGN_IDENTITY ?= $(shell security find-identity -v -p codesigning | awk '/"Apple Development:/ { id=$$2; n++ } END { print (n == 1 ? id : "-") }')

.PHONY: build bundle install uninstall clean

build:
	swift build -c release

bundle: build
	@mkdir -p "$(STAGE)/Contents/MacOS" "$(STAGE)/Contents/Resources"
	@cp .build/release/Rift "$(STAGE)/Contents/MacOS/"
	@cp Info.plist "$(STAGE)/Contents/"
	@cp AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$(STAGE)/Contents/Resources/"
	@codesign -f -s "$(SIGN_IDENTITY)" "$(STAGE)"
	@codesign --verify --strict "$(STAGE)"

install: bundle
	@mkdir -p "$(PREFIX)"
	@if test -d "$(PREFIX)/$(APP)"; then \
		test "$$(plutil -extract CFBundleIdentifier raw "$(PREFIX)/$(APP)/Contents/Info.plist")" = local.rift.Rift || exit 1; \
		pkill -x Rift || true; sleep 0.5; \
		! pgrep -x Rift >/dev/null || exit 1; \
	fi
	@ditto "$(STAGE)" "$(PREFIX)/$(APP)"
	@codesign --verify --strict "$(PREFIX)/$(APP)"
	@open "$(PREFIX)/$(APP)"

uninstall:
	@pkill -x Rift || true
	@rm -rf "$(PREFIX)/$(APP)"

clean:
	swift package clean
