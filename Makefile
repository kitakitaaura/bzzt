PREFIX ?= $(HOME)/.local
LABEL = io.github.kitakitaaura.bzzt
DOMAIN = gui/$(shell id -u)
AGENT = $(HOME)/Library/LaunchAgents/$(LABEL).plist
SOURCES = main.swift detector.swift feel.swift recogniser.swift predictor.swift control.swift menubar.swift volume.swift listen.swift
# A certificate of yours called "bzzt", if there is one, keeps macOS's permission across rebuilds. See README.md.
SIGNER = $(shell security find-identity -p codesigning | grep -q '"bzzt"' && echo bzzt || echo -)
TESTED = detector.swift feel.swift recogniser.swift predictor.swift

# bzzt.plist goes inside the program, so macOS can show why it asks for system audio.
bzzt: $(SOURCES) bzzt.plist
	mkdir -p build
	swiftc -O $(SOURCES) -o build/bzzt -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker bzzt.plist
	codesign --force --sign $(SIGNER) --identifier io.github.kitakitaaura.bzzt build/bzzt
	mv -f build/bzzt bzzt  # a rename, so a copy that is running isn't disturbed

install: bzzt
	mkdir -p "$(PREFIX)/bin"
	install -m 755 bzzt "$(PREFIX)/bin/bzzt"

# Runs `bzzt listen` in the background from now on, and at every login. Run it again after a rebuild.
autostart: bzzt
	mkdir -p "$(HOME)/Library/LaunchAgents"
	sed 's|BZZT_PATH|$(CURDIR)/bzzt|' login.plist > "$(AGENT)"
	launchctl enable $(DOMAIN)/$(LABEL)
	launchctl bootout $(DOMAIN)/$(LABEL) 2>/dev/null || true
	while launchctl print $(DOMAIN)/$(LABEL) >/dev/null 2>&1; do sleep 0.2; done
	launchctl bootstrap $(DOMAIN) "$(AGENT)"

# Stops it and keeps it off. Its settings file stays, switched off.
autostop:
	launchctl disable $(DOMAIN)/$(LABEL)
	launchctl bootout $(DOMAIN)/$(LABEL) 2>/dev/null || true

test: $(TESTED) tests/main.swift
	mkdir -p build
	swiftc -O $(TESTED) tests/main.swift -o build/tests
	./build/tests

clean:
	rm -rf bzzt build

.PHONY: install autostart autostop test clean
