NASM ?= nasm
NASMFLAGS = -f elf64 -Wall -Werror -w-reloc-rel-dword -g -F dwarf
CXXFLAGS ?= -O2
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(if $(XDG_DATA_HOME),$(XDG_DATA_HOME),$(PREFIX)/share)

.PHONY: all check check-window docker-check clean install
all: textembly

textembly.o: textembly.asm
	$(NASM) $(NASMFLAGS) -o $@ $<

textembly: textembly.cpp textembly.o
	$(CXX) -std=c++17 $(CXXFLAGS) -Wall -Wextra -Wl,--as-needed $(LDFLAGS) -o $@ $^ $$(fltk-config --cxxflags --ldflags)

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

clean:
	$(RM) textembly textembly.o textembly-core.so

install: textembly
	install -d "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)/applications"
	install -s -m 755 textembly "$(DESTDIR)$(BINDIR)/textembly"
	sed 's|^Exec=.*|Exec="$(BINDIR)/textembly" -- %f|' textembly.desktop > "$(DESTDIR)$(DATADIR)/applications/textembly.desktop"
	@if command -v update-desktop-database >/dev/null; then update-desktop-database "$(DESTDIR)$(DATADIR)/applications"; fi
