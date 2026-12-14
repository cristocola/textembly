# A plain desktop system for `make install-check`, built from the distribution
# in BASE: a user account, an X server, the usual desktop libraries and the
# tools a desktop uses to pick the default app. EXTRA adds Debian packages.
ARG BASE=ubuntu:24.04
FROM ${BASE}
ARG EXTRA=
RUN . /etc/os-release; case "$ID" in \
    ubuntu|debian) \
        apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
            libgtk-3-0 libpangoxft-1.0-0 libxft2 libxinerama1 fonts-dejavu-core \
            xvfb xdotool xdg-utils desktop-file-utils libglib2.0-bin file python3 wget ca-certificates $EXTRA \
        && rm -rf /var/lib/apt/lists/* ;; \
    fedora) \
        dnf install -y --setopt=install_weak_deps=False \
            gtk3 pango libXft libXinerama dejavu-sans-mono-fonts \
            xorg-x11-server-Xvfb xdotool xdg-utils desktop-file-utils glib2 file python3 curl which \
        && dnf clean all ;; \
    opensuse-tumbleweed) \
        zypper --non-interactive install --no-recommends \
            libgtk-3-0 libXft2 libXinerama1 dejavu-fonts \
            xorg-x11-server-Xvfb xdotool xdg-utils desktop-file-utils glib2-tools file python3 curl shadow which findutils \
        && zypper clean -a ;; \
    arch) \
        pacman -Syu --noconfirm --needed gtk3 pango libxft libxinerama ttf-dejavu \
            xorg-server-xvfb xdotool xdg-utils desktop-file-utils glib2 file python curl which \
        && pacman -Scc --noconfirm ;; \
    *) echo "no package list for $ID" >&2; exit 1 ;; \
    esac
RUN useradd --create-home tester
USER tester
WORKDIR /home/tester
