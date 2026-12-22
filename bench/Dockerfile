# A clean Arch Linux with Textembly's build tools and seven other editors, for
# `make bench`. Everything runs in its own Xvfb; nothing reaches the desktop.
FROM archlinux:base-devel
LABEL textembly-bench=1
RUN pacman -Syu --noconfirm --needed nasm fltk xorg-server-xvfb imagemagick \
        gsfonts noto-fonts inter-font python python-xlib python-numpy python-matplotlib \
        kate plasma-integration gedit gnome-text-editor mousepad geany emacs code \
 && pacman -Scc --noconfirm
RUN useradd --create-home bench
USER bench
WORKDIR /home/bench
CMD ["sh", "-c", "cp -a /src/. build && make -C build textembly && python3 build/bench/run.py build/textembly /out && python3 build/bench/charts.py /out"]
