NASM ?= nasm
NASMFLAGS = -f elf64 -Wall -Werror -w-reloc-rel-dword -g -F dwarf
CXXFLAGS ?= -O2
FLTK_CONFIG ?= fltk-config
FLTK_LIBS ?= $$($(FLTK_CONFIG) --ldflags)
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(if $(XDG_DATA_HOME),$(XDG_DATA_HOME),$(PREFIX)/share)
DISTROS = ubuntu:22.04 ubuntu:24.04 debian:12 debian:13 fedora:42 opensuse/tumbleweed archlinux

.PHONY: all check check-window docker-check release install-check bench clean install
all: textembly

textembly.o: textembly.asm
	$(NASM) $(NASMFLAGS) -o $@ $<

textembly: textembly.cpp textembly.o
	$(CXX) -std=c++17 $(CXXFLAGS) -Wall -Wextra -Wl,--as-needed $(LDFLAGS) -o $@ $^ \
		$$($(FLTK_CONFIG) --cxxflags) $(FLTK_LIBS)

# The file core as a shared library, so tests/core.py can call it directly.
textembly-core.so: textembly.o
	$(CC) -shared -o $@ $<

check: textembly-core.so
	python3 tests/core.py ./textembly-core.so

check-window: textembly
	python3 tests/window.py ./textembly

# Both checks in a clean Arch Linux container; the repository is mounted read-only.
docker-check:
	docker build -q -t textembly-check tests
	docker run --rm --network none -v "$(CURDIR)":/src:ro textembly-check

# The release files in dist/: the program with FLTK linked in, built on
# Ubuntu 22.04, its menu entry, the install script and their checksums.
release:
	mkdir -p dist
	docker build -q -t textembly-release release
	docker run --rm --network none --user "$$(id -u):$$(id -g)" \
		-v "$(CURDIR)":/src:ro -v "$(CURDIR)/dist":/out textembly-release
	cp textembly.desktop install.sh dist/
	cd dist && sha256sum textembly textembly.desktop install.sh > SHA256SUMS

# Installs dist/ with install.sh on each distribution in $(DISTROS) and opens
# a file through the desktop's default app. Then runs the program on Wayland
# in Sway and in Weston.
install-check: release
	@for base in $(DISTROS); do \
		image=textembly-distro:$$(echo "$$base" | tr ':/' '--'); \
		docker build -q --build-arg BASE="$$base" -t "$$image" -f tests/distro.Dockerfile tests >/dev/null || exit 1; \
		docker run --rm --init --network none -v "$(CURDIR)/dist":/dist:ro -v "$(CURDIR)/tests":/tests:ro \
			"$$image" sh /tests/install-check.sh || exit 1; \
	done
	@docker build -q --build-arg BASE=debian:13 --build-arg EXTRA="sway weston grim" \
		-t textembly-distro:wayland -f tests/distro.Dockerfile tests >/dev/null
	@docker run --rm --init --network none -v "$(CURDIR)/dist":/dist:ro -v "$(CURDIR)/tests":/tests:ro \
		textembly-distro:wayland sh /tests/wayland-check.sh

# Times Textembly against other editors opening one file, in a clean
# container, and redraws the figures in docs/.
bench:
	mkdir -p docs
	docker build -q -t textembly-bench bench
	docker run --rm --init --network none --memory 16g --memory-swap 16g \
		-v "$(CURDIR)":/src:ro -v "$(CURDIR)/docs":/out textembly-bench

clean:
	$(RM) -r textembly textembly.o textembly-core.so dist

install: textembly
	install -d "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)/applications"
	install -s -m 755 textembly "$(DESTDIR)$(BINDIR)/textembly"
	sed 's|^Exec=.*|Exec=$(BINDIR)/textembly -- %f|' textembly.desktop > "$(DESTDIR)$(DATADIR)/applications/textembly.desktop"
	@if command -v update-desktop-database >/dev/null; then update-desktop-database "$(DESTDIR)$(DATADIR)/applications"; fi
