PREFIX ?= $(HOME)/.local
SOURCES = main.swift detector.swift listen.swift

# bzzt.plist goes inside the program, so macOS can show why it asks for system audio.
bzzt: $(SOURCES) bzzt.plist
	mkdir -p build
	swiftc -O $(SOURCES) -o build/bzzt -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker bzzt.plist
	codesign --force --sign - --identifier io.github.kitakitaaura.bzzt build/bzzt
	mv -f build/bzzt bzzt  # a rename, so a copy that is running isn't disturbed

install: bzzt
	mkdir -p "$(PREFIX)/bin"
	install -m 755 bzzt "$(PREFIX)/bin/bzzt"

test: detector.swift tests/main.swift
	mkdir -p build
	swiftc -O detector.swift tests/main.swift -o build/tests
	./build/tests

clean:
	rm -rf bzzt build

.PHONY: install test clean
