PREFIX ?= $(HOME)/.local

bzzt: bzzt.swift
	swiftc -O bzzt.swift -o bzzt

install: bzzt
	mkdir -p "$(PREFIX)/bin"
	install -m 755 bzzt "$(PREFIX)/bin/bzzt"

clean:
	rm -f bzzt

.PHONY: install clean
