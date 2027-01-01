#!/bin/bash
# Builds poa (release: -O3, POA_FAST for the model units) and the tests
# (-O1 with every check on) into build/ (or $1).
#   ./build.sh            -> build/poa, build/tests/*
#   FPC="fpc -Pi386" ./build.sh build32
# poa --version shows the commit from POA_COMMIT, taken from git when it is
# not set (a build outside git says "commit:" and nothing).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
export POA_COMMIT=${POA_COMMIT:-$(git -C "$HERE" describe --always --dirty --abbrev=7 2> /dev/null || true)}
OUT=${1:-build}
FPC=${FPC:-fpc}
# FPC gets paths relative to the repository: on Windows (Git Bash) an
# absolute /d/a/... path would reach it mangled. OUT is relative to it too.
cd "$HERE"
HERE=.
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) EXE=.exe ;; *) EXE= ;; esac
mkdir -p "$OUT/rel" "$OUT/tests/u" "$OUT/c"
# a C compiler given by its full path (MSYS2's MinGW-w64 gcc on Windows)
# needs its own folder on PATH for its DLLs and its cc1/as; without it, it
# fails without a word (from PJA's test.sh)
case ${CC:-} in /*) PATH=$(dirname "$CC"):$PATH; export PATH ;; esac
# the vendored PPA's C part (the covers' PNGs: its models, libdeflate,
# zopfli and zlib-ng; its own PJA's C too), then the vendored PJA's (the covers' JPEGs),
# which replaces those PJA objects with POA's PJA: objects found through -Fo
sh vendor/ppa/pas/build_c.sh "$OUT/c" > "$OUT/cc.log" 2>&1 || { cat "$OUT/cc.log"; exit 1; }
sh vendor/pja/pas/build_c.sh "$OUT/c" >> "$OUT/cc.log" 2>&1 || { cat "$OUT/cc.log"; exit 1; }
# POA's own C (the models' bit)
sh pas/build_c.sh "$OUT/c" >> "$OUT/cc.log" 2>&1 || { cat "$OUT/cc.log"; exit 1; }
V="-Fuvendor/pja/pas -Fivendor/pja/pas -Fuvendor/ppa/pas -Fivendor/ppa/pas -Fo$OUT/c"
# -B: the program is rebuilt every time, so that it takes the commit and the date
$FPC -B -O3 -dPOA_FAST -dPJA_FAST -dPPA_FAST $V -Fu"$HERE/pas" -FU"$OUT/rel" -o"$OUT/poa$EXE" "$HERE/pas/poa.pas" > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
cp "$OUT/fpc.log" "$OUT/fpc-poa.log"
for t in test_ogg test_vorbis test_vbmodel test_vb6 test_opus test_silk test_opmodel test_op6 test_theora test_thmodel test_th6 test_speex test_sxmodel test_sx6 test_flac test_flmodel test_fl6 test_pipe test_side test_runs test_big test_join test_setups test_blake3; do
  $FPC -O1 $V -Fu"$HERE/pas" -FU"$OUT/tests/u" -o"$OUT/tests/$t$EXE" "$HERE/pas/tests/$t.pas" > "$OUT/fpc.log" 2>&1 \
    || { cat "$OUT/fpc.log"; exit 1; }
done
# format 6's models without vectors: the same bytes (.github/test.sh)
sh pas/build_c.sh "$OUT/cs" -DPOA_SCALAR >> "$OUT/cc.log" 2>&1 || { cat "$OUT/cc.log"; exit 1; }
for t in test_th6 test_vb6 test_op6 test_fl6 test_sx6; do
  mkdir -p "$OUT/tests/us"
  $FPC -O1 -Fo"$OUT/cs" -Fu"$HERE/pas" -FU"$OUT/tests/us" -o"$OUT/tests/${t}s$EXE" "$HERE/pas/tests/$t.pas" > "$OUT/fpc.log" 2>&1 \
    || { cat "$OUT/fpc.log"; exit 1; }
done
# poa1, the zpaq-std plugin's stream (pas/plugin)
$FPC -O1 $V -Fu"$HERE/pas" -Fu"$HERE/pas/plugin" -Fi"$HERE/pas/plugin" -FU"$OUT/tests/u" -o"$OUT/tests/test_poa1$EXE" "$HERE/pas/tests/test_poa1.pas" > "$OUT/fpc.log" 2>&1 \
  || { cat "$OUT/fpc.log"; exit 1; }
echo "built $OUT/poa and $OUT/tests"
