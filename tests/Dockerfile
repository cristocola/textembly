# A clean Arch Linux for `make docker-check`: it builds Textembly from the
# repository (mounted read-only at /src) and runs both test suites.
FROM archlinux:base-devel
LABEL textembly-check=1
RUN pacman -Syu --noconfirm --needed nasm fltk python xorg-server-xvfb xdotool \
        imagemagick ttf-dejavu \
 && pacman -Scc --noconfirm
RUN useradd --create-home tester
USER tester
WORKDIR /home/tester
CMD ["sh", "-c", "cp -a /src/. build && cd build && make clean && make check check-window"]
