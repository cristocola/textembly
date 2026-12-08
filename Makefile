NASM ?= nasm
NASMFLAGS = -f elf64 -Wall -Werror -w-reloc-rel-dword -g -F dwarf
PREFIX ?= $(HOME)/.local
BINDIR ?= $(PREFIX)/bin
DATADIR ?= $(if $(XDG_DATA_HOME),$(XDG_DATA_HOME),$(PREFIX)/share)

.PHONY: all window check clean install install-window
all: textembly
window: textembly-window

textembly: textembly.o
	$(CC) $(LDFLAGS) -pie -o $@ $^

textembly.o: textembly.asm
	$(NASM) $(NASMFLAGS) -o $@ $<

textembly-window-core.o: textembly.asm
	$(NASM) -D WINDOW_CORE $(NASMFLAGS) -o $@ $<

textembly-window: textembly-window.cpp textembly-window-core.o
	$(CXX) -std=c++17 -O2 -Wall -Wextra -Wl,--as-needed $(LDFLAGS) -o $@ $^ $$(fltk-config --cxxflags --ldflags)

check: textembly
	python3 tests/smoke.py ./textembly

clean:
	$(RM) textembly textembly.o textembly-window-core.o textembly-window

# Both install targets register the same "Textembly" Open With entry;
# the last one installed decides whether it opens a terminal or a window.
install: textembly
	install -d "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)/applications"
	install -s -m 755 textembly "$(DESTDIR)$(BINDIR)/textembly"
	sed 's|^Exec=.*|Exec="$(BINDIR)/textembly" -- %f|' textembly.desktop > "$(DESTDIR)$(DATADIR)/applications/textembly.desktop"
	@if command -v update-desktop-database >/dev/null; then update-desktop-database "$(DESTDIR)$(DATADIR)/applications"; fi

install-window: textembly-window
	install -d "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)/applications"
	install -s -m 755 textembly-window "$(DESTDIR)$(BINDIR)/textembly-window"
	sed -e 's|^Exec=.*|Exec="$(BINDIR)/textembly-window" -- %f|' -e 's|^Terminal=true$$|Terminal=false|' textembly.desktop > "$(DESTDIR)$(DATADIR)/applications/textembly.desktop"
	@if command -v update-desktop-database >/dev/null; then update-desktop-database "$(DESTDIR)$(DATADIR)/applications"; fi
