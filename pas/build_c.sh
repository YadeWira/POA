#!/bin/sh
# POA's own C (poacore.c: the models' bit) as an object for FreePascal to
# link: poacm.pas takes it with {$L poacore.o}, found through -Fo<dir>.
#
#   pas/build_c.sh <out dir> [extra C flags]
#
# CC picks the compiler (cc by default): gcc or clang, native or a cross
# compiler (x86_64-w64-mingw32-gcc, i686-w64-mingw32-gcc, "gcc -m32").
# As PJA's build_c.sh: no stack protector, no loop turned into a library
# call (-fno-tree-loop-distribute-patterns, clang's -fno-builtin), -fwrapv
# and -ffp-contract=off for the same arithmetic everywhere, no
# position-independent code where the executable is not (32-bit x86).
# 32-bit x86: any 686 with SSE2 (poacm.pas checks for it), told by a flag:
# clang does not know "#pragma GCC target", and without vectors FLAC takes
# four times as long. FreePascal does not keep the stack at 16 bytes:
# -mstackrealign.
set -eu
OUT=${1:?usage: build_c.sh <out dir> [extra C flags]}
shift
HERE=$(cd "$(dirname "$0")" && pwd)
CC=${CC:-cc}
FLAGS="-O3 -fwrapv -ffp-contract=off -fno-stack-protector"
if $CC --version 2>/dev/null | grep -qi clang; then
  FLAGS="$FLAGS -fno-builtin"
  # plain C stays plain: clang makes shifts side by side out of floating
  # point (cvttps2dq), which raises an exception for one by 31 bits or for a
  # lane not used, and FreePascal ends the program on it (.github/test.sh
  # looks for it in the build with vectors)
  case " $* " in *" -DPOA_SCALAR "*) FLAGS="$FLAGS -fno-vectorize -fno-slp-vectorize" ;; esac
else
  FLAGS="$FLAGS -fno-tree-loop-distribute-patterns"
fi
case "$CC $* $($CC -dumpmachine 2>/dev/null)" in
  *-m32*|*i686*|*i386*|*i586*) FLAGS="$FLAGS -fno-pic -march=i686 -msse2 -mstackrealign" ;;
esac
mkdir -p "$OUT"
# shellcheck disable=SC2086
$CC $FLAGS "$@" -c "$HERE/poacore.c" -o "$OUT/poacore.o"
