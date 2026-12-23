#!/bin/sh
# build-fltk.sh SOURCE PREFIX: patches the FLTK source in SOURCE and builds it
# as static libraries into PREFIX. The release program and the AUR package are
# both built with this FLTK. It draws Wayland title bars without GTK.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
source_dir=$1 prefix=$2
patch -d "$source_dir" -p1 < "$here/fltk-wayland.patch"
cmake -S "$source_dir" -B "$source_dir/build" -D CMAKE_BUILD_TYPE=Release \
    -D CMAKE_INSTALL_PREFIX="$prefix" -D CMAKE_POSITION_INDEPENDENT_CODE=ON \
    -D FLTK_BUILD_SHARED_LIBS=OFF -D FLTK_BUILD_GL=OFF -D FLTK_BUILD_FLUID=OFF \
    -D FLTK_BUILD_FLTK_OPTIONS=OFF -D FLTK_BUILD_TEST=OFF \
    -D FLTK_BACKEND_WAYLAND=ON -D FLTK_BACKEND_X11=ON -D FLTK_USE_PANGO=ON \
    -D FLTK_USE_SYSTEM_LIBDECOR=OFF -D FLTK_USE_LIBDECOR_GTK=OFF
cmake --build "$source_dir/build" -j"$(nproc)"
cmake --install "$source_dir/build"
