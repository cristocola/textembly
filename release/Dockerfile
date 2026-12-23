# Builds the release program for any Linux distribution with glibc 2.34 or
# newer. FLTK 1.4 and the C++ runtime are linked in, because most
# distributions ship only FLTK 1.3, and build-fltk.sh patches four Wayland
# faults in FLTK. `make release` writes dist/textembly.
FROM ubuntu:22.04
LABEL textembly-release=1
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        build-essential cmake pkg-config curl ca-certificates bzip2 xz-utils \
        libx11-dev libxext-dev libxinerama-dev libxfixes-dev libxcursor-dev libxrender-dev \
        libxft-dev libfontconfig1-dev libpango1.0-dev libcairo2-dev \
        libwayland-dev wayland-protocols libxkbcommon-dev libdbus-1-dev \
 && rm -rf /var/lib/apt/lists/*
ARG FLTK=1.4.5
ARG FLTK_SHA256=b5a52489b7ffae196db2076adb4c1b18170db0d047f5e93539a382603461564b
COPY build-fltk.sh fltk-wayland.patch /tmp/recipe/
RUN curl -fsSL -o /tmp/fltk.tar.bz2 \
        https://github.com/fltk/fltk/releases/download/release-$FLTK/fltk-$FLTK-source.tar.bz2 \
 && echo "$FLTK_SHA256  /tmp/fltk.tar.bz2" | sha256sum -c \
 && tar -xjf /tmp/fltk.tar.bz2 -C /tmp \
 && sh /tmp/recipe/build-fltk.sh /tmp/fltk-$FLTK /opt/fltk \
 && rm -rf /tmp/fltk* /tmp/recipe
# Ubuntu's nasm 2.15 is too old for textembly.asm; this is the version Arch ships.
ARG NASM=3.02
ARG NASM_SHA256=87336eba53b4acfe917424ab5d500d2b0054d9f5148d35c2273ccf2cfb712f0d
RUN curl -fsSL -o /tmp/nasm.tar.xz https://www.nasm.us/pub/nasm/releasebuilds/$NASM/nasm-$NASM.tar.xz \
 && echo "$NASM_SHA256  /tmp/nasm.tar.xz" | sha256sum -c \
 && tar -xJf /tmp/nasm.tar.xz -C /tmp \
 && cd /tmp/nasm-$NASM && ./configure --prefix=/usr/local && make -j"$(nproc)" && make install \
 && rm -rf /tmp/nasm*
CMD ["sh", "-c", "cp -a /src/. /tmp/build && cd /tmp/build && make clean && make textembly FLTK_CONFIG=/opt/fltk/bin/fltk-config FLTK_LIBS=\"$(/opt/fltk/bin/fltk-config --ldstaticflags) -static-libstdc++ -static-libgcc\" && strip textembly && cp textembly /out/"]
