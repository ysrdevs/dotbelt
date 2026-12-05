#!/bin/sh
# Builds the two encoders macOS does not have, as libraries Dotbelt loads when it needs them:
# LAME, which writes MP3, and libwebp, which writes WebP. Nothing is downloaded: the sources
# are in this folder, unchanged.
#
#   Vendor/build.sh <folder to put the libraries in> [folder to put their licences in]
#
# Xcode runs this when it builds the app, and puts them in the app's Frameworks folder and their
# licences among its resources. To run the checks with them, build them into build/codecs first
# (see the README).
set -e

here=$(cd "$(dirname "$0")" && pwd)
out=${1:?"say where to put the libraries: Vendor/build.sh <folder>"}
work=${DERIVED_FILE_DIR:-"$out/.work"}/codecs
# Dotbelt is for Apple silicon; Xcode says so through ARCHS, and by hand it is the default.
archs=${ARCHS:-arm64}
oldest=${MACOSX_DEPLOYMENT_TARGET:-14.0}
mkdir -p "$out" "$work"

flags="-O2 -w -fPIC -mmacosx-version-min=$oldest"
for arch in $archs; do flags="$flags -arch $arch"; done

# Builds one library from a list of C files, unless it is already newer than all of them.
build() {
    name=$1; folder=$2; extra=$3
    library="$out/lib$name.dylib"
    if [ -f "$library" ] && [ -z "$(find "$here/$folder" "$here/build.sh" -newer "$library" -type f | head -1)" ]; then
        return
    fi
    objects="$work/$name"
    rm -rf "$objects" && mkdir -p "$objects"
    # Every C file is compiled by itself, several at a time. Its place in the folder is kept in
    # the name of what comes out, since two files in different folders can share a name.
    find "$here/$folder" -name '*.c' | sort | while read -r file; do
        printf '%s\n%s\n' "$file" "$objects/$(echo "${file#"$here/"}" | tr '/' '_').o"
    done | xargs -P 8 -n 2 sh -c 'cc '"$flags $extra"' -c "$0" -o "$1"'
    cc $flags -dynamiclib -install_name "@rpath/lib$name.dylib" -o "$library" "$objects"/*.o -lm
    # macOS only loads signed code. Xcode signs with the app's own identity; by hand, with none.
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$library" 2>/dev/null || codesign --force --sign - "$library"
    echo "built $library"
}

build mp3lame lame "-DHAVE_CONFIG_H -I$here/lame -I$here/lame/include -I$here/lame/libmp3lame"
build webp libwebp "-DNDEBUG -fvisibility=hidden -I$here/libwebp"

# Their licences travel with them.
if [ -n "$2" ]; then
    mkdir -p "$2"
    cp "$here/lame/COPYING" "$2/LAME licence (LGPL).txt"
    cp "$here/lame/LICENSE" "$2/LAME notes.txt"
    cp "$here/libwebp/COPYING" "$2/libwebp licence.txt"
    cp "$here/libwebp/PATENTS" "$2/libwebp patents.txt"
fi
