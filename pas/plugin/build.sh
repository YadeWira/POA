#!/bin/sh
# poa1, POA's zpaq-std plugin (poa_zpaqstd.pas), as a shared library:
#   pas/plugin/build.sh <out dir>   -> <out dir>/poa.so (poa.dll with a
#   MinGW CC and FPC="fpc -Twin64 -Px86_64", poa.dylib on macOS)
# zpaq-std loads it from the codecs folder next to its binary.
# POA_COMMIT (the card's commit) is the repository's HEAD when not given.
set -eu
OUT=${1:?usage: build.sh <out dir>}
apath() {
  p=$(cd "$1" && pwd)
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) p=$(echo "$p" | sed -E 's|^/([A-Za-z])/|\1:/|') ;; esac
  echo "$p"
}
HERE=$(apath "$(dirname "$0")"); PAS=$(dirname "$HERE"); VEND=$(apath "$PAS/../vendor/pja/pas"); VPPA=$(apath "$PAS/../vendor/ppa/pas")
FPC=${FPC:-fpc}
CC=${CC:-cc}
POA_COMMIT=${POA_COMMIT:-$(git -C "$PAS" rev-parse --short HEAD 2>/dev/null || echo)}
export POA_COMMIT
mkdir -p "$OUT/c" "$OUT/u"
OUT=$(apath "$OUT")
WIN=; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) WIN=1 ;; esac
case "$CC $FPC" in *mingw*|*-Twin*) WIN=1 ;; esac
if [ -n "$WIN" ]; then PIC=; EXT=dll; else PIC=-fPIC; EXT=so; fi
LDN=
if [ -z "$WIN" ] && [ "$(uname -s)" = Darwin ]; then EXT=dylib; LDN="-k-install_name -k@rpath/poa.dylib"; fi
CC="$CC" sh "$VPPA/build_c.sh" "$OUT/c" $PIC
CC="$CC" sh "$VEND/build_c.sh" "$OUT/c" $PIC
CG=; [ -n "$PIC" ] && CG=-Cg
MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' $FPC -O3 -dPOA_FAST -dPJA_FAST -dPPA_FAST $CG $LDN -Fu"$PAS" -Fi"$PAS" -Fu"$HERE" -Fi"$HERE" -Fu"$VEND" -Fi"$VEND" -Fu"$VPPA" -Fi"$VPPA" -Fo"$OUT/c" -FU"$OUT/u" -o"$OUT/poa.$EXT" "$HERE/poa_zpaqstd.pas" \
  > "$OUT/fpc.log" 2>&1 || { cat "$OUT/fpc.log"; exit 1; }
echo "$OUT/poa.$EXT"
