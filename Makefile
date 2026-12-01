# MacGamingFixes. `make build` makes build/MacGamingFixes.app, `make dmg` wraps it into the installer,
# `make test` runs every check.
PAYLOAD := Sources/MGF/Resources/Payload
# Stable CrossOver's Wine is x86_64 (it runs under Rosetta); preview builds add a native arm64 server
# and arm64 unix libraries. The libraries are universal, so one payload fits every one of them.
CC_PAYLOAD := clang -arch x86_64 -arch arm64 -O2 -mmacosx-version-min=10.15 -dynamiclib

.PHONY: payload build dmg sign run test site clean

payload: $(PAYLOAD)/wineserver_fix.dylib $(PAYLOAD)/winecoreaudio.so $(PAYLOAD)/ntdll.so

# Both depend on this file too: the compiler flags live here, and a library built with older ones
# (say, for x86_64 alone) would otherwise count as up to date.
$(PAYLOAD)/wineserver_fix.dylib: native/wineserver_fix.c Makefile
	mkdir -p $(PAYLOAD)
	$(CC_PAYLOAD) $< -o $@

# The wrapper re-exports whatever sits next to it as winecoreaudio_real.so. At link time that is an
# empty stub with that install name; on the user's machine it is a copy of the real driver, so
# installing needs no developer tools.
$(PAYLOAD)/winecoreaudio.so: native/coreaudio_iobuf.c Makefile
	mkdir -p build/stub $(PAYLOAD)
	$(CC_PAYLOAD) -x c /dev/null -install_name @loader_path/winecoreaudio_real.so -o build/stub/winecoreaudio_real.so
	$(CC_PAYLOAD) $< -framework CoreAudio -Wl,-reexport_library,build/stub/winecoreaudio_real.so -o $@

# Same trick for the unix side of ntdll: the wrapper re-exports ntdll_real.so, a copy of the real library.
$(PAYLOAD)/ntdll.so: native/ntdll_chromium.c Makefile
	mkdir -p build/stub $(PAYLOAD)
	$(CC_PAYLOAD) -x c /dev/null -install_name @loader_path/ntdll_real.so -o build/stub/ntdll_real.so
	$(CC_PAYLOAD) $< -install_name @rpath/ntdll.so -Wl,-reexport_library,build/stub/ntdll_real.so -o $@

build: payload
	swift build -c release
	scripts/bundle.sh

# build/MacGamingFixes-<version>.dmg
dmg: build
	scripts/dmg.sh

# build/MacGamingFixes-<version>.dmg.sig: the app installs an update only when this signature matches the key
# it ships with. Both files go into the GitHub release. Needs the release key in the maintainer's keychain.
sign: dmg
	swift scripts/sign-update.swift build/MacGamingFixes-$$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" scripts/Info.plist).dmg

run: build
	open build/MacGamingFixes.app

test: payload
	swift test
	scripts/check-strings.py

# docs/ is the GitHub Pages site: the landing pages, the articles as HTML, the social preview image.
site:
	scripts/site.py

clean:
	rm -rf .build build $(PAYLOAD)/*.dylib $(PAYLOAD)/*.so
