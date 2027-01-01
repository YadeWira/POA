#!/bin/sh
# What CI runs on every platform: build (FPC from $FPC), the unit tests,
# the command line's checks, the round trip of every sample, libpoa (its C
# test, and 7-Zip with the plugin where there is one), and hash.txt:
# the SHA-256 of every sample's .poa, which must be the same everywhere.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
cd "$HERE"
case ${CC:-} in /*) PATH=$(dirname "$CC"):$PATH; export PATH ;; esac
./build.sh build/ci
OUT=$HERE/build/ci
FPC=${FPC:-fpc}
T=$OUT/tests
# each step: its last line, and the whole output if it fails (a pipe
# into tail would hide the exit code)
step() {
  "$@" > "$OUT/step.txt" 2>&1 || { cat "$OUT/step.txt"; echo "FAIL: $*"; exit 1; }
  tail -1 "$OUT/step.txt"
}
# steps that do not depend on each other, one a line, $JOBS at once: each
# one's last line as it ends, and the whole output of one that fails
JOBS=${JOBS:-4}
export OUT T
steps() {
  rm -rf "$OUT/steps"; mkdir -p "$OUT/steps"
  tr '\n' '\0' | xargs -0 -P "$JOBS" -n 1 sh -c '
    o="$OUT/steps/$$.txt"
    if sh -c "$1" > "$o" 2>&1; then tail -1 "$o"; else cat "$o"; echo "FAIL: $1"; exit 1; fi' sh
}
# the plugin and libpoa build beside the first tests (each compiles PJA's
# and PPA's C again, minutes on one core); waited for where they are used
sh pas/plugin/build.sh "$OUT/plugin" > "$OUT/plugin.log" 2>&1 & BPLUGIN=$!
(
  # a C compiler given by its full path (MSYS2's MinGW-w64 gcc on Windows)
  # needs its own folder on PATH for its DLLs and its cc1/as; without it, it
  # fails without a word (from PJA's test.sh)
  case ${CC:-} in /*) PATH=$(dirname "$CC"):$PATH; export PATH ;; esac
  exec sh pas/lib/build.sh "$OUT/lib"
) > "$OUT/lib.log" 2>&1 & BLIB=$!
# same: two programs that must say the same of the same files
cat > "$OUT/same.sh" <<'EOS'
A=$1; B=$2; shift 2
VA=$(eval "$A" '"$@"' | tail -1); VB=$(eval "$B" '"$@"' | tail -1)
[ -n "$VA" ] && [ "$VA" = "$VB" ] || { echo "$A ($VA) and $B ($VB) differ"; exit 1; }
echo "$A and $B, the same: $VA"
EOS
# - the Vorbis model's bit in C (poacore.c) and in Pascal: the same streams
# - format 6's models with vectors and in plain C: the same streams
# - test_pipe, the check beside the encoder: the same .poa, a flipped bit
#   always found (a file of each kind; slow with the checks on)
steps <<'EOS' || exit 1
"$T/test_blake3" pas/tests/kat.txt
"$T/test_side"
"$T/test_runs"
"$T/test_big"
"$T/test_join"
"$T/test_setups"
"$T/test_ogg" tests/ogg/*
"$T/test_vorbis" tests/ogg/*.og?
"$T/test_vbmodel" tests/ogg/*.og?
sh "$OUT/same.sh" "$T/test_vbmodel" "VBNOC=1 $T/test_vbmodel" tests/ogg/vorbis_q3_8000_mono.ogg tests/ogg/vorbis_51.ogg
"$T/test_opus" tests/ogg/*.opus
"$T/test_silk" tests/ogg/*.opus
"$T/test_opmodel" tests/ogg/*.opus
"$T/test_op6" tests/ogg/*.opus
sh "$OUT/same.sh" "$T/test_op6" "$T/test_op6s" tests/ogg/*.opus
"$T/test_theora" tests/ogg/*.ogv
"$T/test_thmodel" tests/ogg/*.ogv
"$T/test_th6" tests/ogg/*.ogv
"$T/test_vb6" tests/ogg/vorbis_*.ogg tests/ogg/theora_vorbis.ogv
sh "$OUT/same.sh" "$T/test_th6" "$T/test_th6s" tests/ogg/*.ogv
sh "$OUT/same.sh" "$T/test_vb6" "$T/test_vb6s" tests/ogg/vorbis_*.ogg
"$T/test_speex" tests/ogg/*.spx
"$T/test_sxmodel" tests/ogg/*.spx
"$T/test_flac" tests/ogg/*.oga
"$T/test_fl6" tests/ogg/*.oga tests/ogg/*.flac
"$T/test_sx6" tests/ogg/*.spx
sh "$OUT/same.sh" "$T/test_sx6" "$T/test_sx6s" tests/ogg/*.spx
sh "$OUT/same.sh" "$T/test_fl6" "$T/test_fl6s" tests/ogg/*.oga tests/ogg/*.flac
"$T/test_flmodel" tests/ogg/*.oga
"$T/test_pipe" tests/ogg/vorbis_click.ogg tests/ogg/vorbis_cover_jpeg.ogg tests/ogg/opus_16k_mono.opus tests/ogg/speex_16k.spx
"$T/test_pipe" tests/ogg/theora_vorbis.ogv tests/ogg/flac_covers.oga tests/ogg/flac_native_id3.flac
"$T/test_poa1" -seg "$OUT/seg" tests/ogg/*
POA="$OUT/poa" pas/tests/cli.sh
"$OUT/poa" selftest
POA="$OUT/poa" LC_ALL=C pas/tests/corpus.sh tests/ogg/*
EOS
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) EXE=.exe ;; *) EXE= ;; esac
echo "== the zpaq-std plugin"
# it builds (pas/plugin/build.sh); on Linux, its ZPAQL decoder is the one
# its sources give, and runs (tools/zpaql, Python: slow, so the smallest
# sample, alone and twice in one block; on 64-bit Linux only: Python's
# result does not depend on the platform) on poa1's segment
wait "$BPLUGIN" || { cat "$OUT/plugin.log"; echo "FAIL: the zpaq-std plugin did not build"; exit 1; }
tail -1 "$OUT/plugin.log"
# with almost no memory, on threads the plugin has never seen
if [ "$(uname -s)" = Linux ]; then
  ${CC:-cc} -O1 pas/plugin/test_lowmem_zs.c -o "$OUT/plugin/test_lowmem_zs" -ldl -pthread
  step "$OUT/plugin/test_lowmem_zs" "$OUT/plugin/poa.so" tests/ogg/vorbis_click.ogg
fi
X32=; case "${CC:-} $FPC" in *-m32*|*i386*) X32=1 ;; esac
POADEC=
if [ "$(uname -s)" = Linux ] && [ -z "$X32" ] && command -v python3 > /dev/null; then
  step python3 tools/zpaql/gen_poadec.py --check
  # minutes on one core: beside the steps that follow, its result read at the end
  python3 tools/zpaql/test_poadec.py "$OUT/seg" tests/ogg/vorbis_click.ogg > "$OUT/poadec.txt" 2>&1 &
  POADEC=$!
fi
echo "== what earlier releases wrote"
# every .poa a published release wrote still extracts byte for byte
# (doc/STABILITY.md): tests/poaN holds format N's, from the release that
# first wrote it
R="$OUT/ref"; rm -rf "$R"; mkdir -p "$R"
nref=0
for f in tests/poa*/*.poa; do
  o=$(basename "$f" .poa)
  "$OUT/poa$EXE" x -q -f -o "$R/$o" "$f" && cmp -s "tests/ogg/$o" "$R/$o" \
    || { echo "FAIL: $f does not extract to tests/ogg/$o"; exit 1; }
  nref=$((nref + 1))
done
[ "$nref" -ge 60 ] || { echo "FAIL: only $nref reference files"; exit 1; }
echo "$nref reference files of earlier releases back byte for byte"
# a file is written in the oldest format that holds it (doc/STABILITY.md):
# 1 if nothing goes through a model; with frames of any codec that do, 6
# (theora_badsetup: by its Speex stream); a small file with FLAC or Speex as
# format 5 has it, where that comes out smaller
for c in vorbis_click.ogg:6 vorbis_9ch.ogg:1 vorbis_amp33.ogg:1 vorbis_nobooks.ogg:6 opus_64k_st.opus:6 opus_16k_mono.opus:6 theora_vorbis.ogv:6 theora_badsetup.ogg:6 speex_16k.spx:6 flac_mono.oga:6 flac_covers.oga:6 flac_native.flac:6 flac_native_id3.flac:6 flac_51_twins.flac:6 flac_24.flac:5 flac_24_bursts.flac:5 vorbis_two_covers.ogg:6; do
  o=${c%:*}; want=${c#*:}
  "$OUT/poa$EXE" a -q -f -o "$R/$o.poa" "tests/ogg/$o"
  got=$(od -An -tu1 -j4 -N1 "$R/$o.poa" | tr -d ' ')
  [ "$got" = "$want" ] || { echo "FAIL: $o written as format $got, not $want"; exit 1; }
done
echo "the oldest format that holds a file: 1 with no model, 6 with Vorbis, Opus, FLAC, Speex or Theora"
echo "== a name in UTF-8, in what the command writes to a file"
# --json and list, to a file, carry the name as UTF-8 on every system
# (on Windows the console's code page would turn it into "?": poaconsole)
U="$OUT/u8"; rm -rf "$U"; mkdir -p "$U"
name='señal 動画.ogg'
cp tests/ogg/vorbis_click.ogg "$U/$name"
"$OUT/poa$EXE" a -q --json --output-dir="$U" "$U/$name" > "$U/a.json" || { echo "FAIL: a on a UTF-8 name"; exit 1; }
"$OUT/poa$EXE" list "$U/$name.poa" > "$U/list.txt" || { echo "FAIL: list on a UTF-8 name"; exit 1; }
"$OUT/poa$EXE" info "$U/$name" > "$U/info.txt" || { echo "FAIL: info on a UTF-8 name"; exit 1; }
for f in a.json list.txt info.txt; do
  LC_ALL=C grep -q "$(printf 'se\303\261al \345\213\225\347\224\273')" "$U/$f" \
    || { echo "FAIL: $f does not carry the name in UTF-8"; cat "$U/$f"; exit 1; }
done
"$OUT/poa$EXE" x -q -f -o "$U/back.ogg" "$U/$name.poa" && cmp -s tests/ogg/vorbis_click.ogg "$U/back.ogg" \
  || { echo "FAIL: the UTF-8 name does not come back"; exit 1; }
echo "a.json, list and info: the name in UTF-8"
echo "== libpoa"
# (the test program needs the compiler's own folder on PATH too)
case ${CC:-} in /*) PATH=$(dirname "$CC"):$PATH; export PATH ;; esac
# a few samples of each codec: the test runs each one several ways
# (in four groups at once, a Vorbis file in each)
LIBSET1="tests/ogg/vorbis_click.ogg tests/ogg/vorbis_51.ogg tests/ogg/opus_16k_mono.opus tests/ogg/opus_silk_st_fec.opus"
LIBSET2="tests/ogg/vorbis_q3_8000_mono.ogg tests/ogg/opus_64k_st.opus"
LIBSET3="tests/ogg/vorbis_chained.ogg tests/ogg/theora_vorbis.ogv tests/ogg/opus_hybrid_fec.opus"
LIBSET4="tests/ogg/vorbis_click.ogg tests/ogg/speex_16k.spx tests/ogg/flac_mono.oga tests/ogg/flac_native.flac"
wait "$BLIB" || { cat "$OUT/lib.log"; echo "FAIL: libpoa did not build"; exit 1; }
LIBF=$(tail -1 "$OUT/lib.log")
# its C objects call no library either (the DLL has no C runtime)
# (the objects' own symbols aside: poa7z.o calls poafilter.o)
# (the 32-bit PIC objects name the GOT, which the linker makes: not a library)
# poacore.c for 32-bit x86, where a 64-bit division would ask for a library that is not linked
if [ "$(uname -s)" = Linux ] && CC="gcc -m32" sh pas/build_c.sh "$OUT/c32" > /dev/null 2>&1; then
  U=$(nm -u "$OUT/c32/poacore.o")
  [ -z "$U" ] || { echo "FAIL: poacore.c on 32 bits asks for $U"; exit 1; }
fi
if [ "$(uname -s)" = Linux ] && command -v nm > /dev/null; then
  nm "$OUT"/lib/c/*.o | awk '$2 ~ /^[TDBR]$/ {print $3}' | sort -u > "$OUT/lib/defined.txt"
  nm -u "$OUT"/lib/c/*.o | awk 'NF {print $NF}' | grep -v ':$' | grep -vx '_GLOBAL_OFFSET_TABLE_' | sort -u | comm -23 - "$OUT/lib/defined.txt" > "$OUT/lib/undefined.txt"
  if [ -s "$OUT/lib/undefined.txt" ]; then cat "$OUT/lib/undefined.txt"; echo "FAIL: libpoa's C objects need a library"; exit 1; fi
fi
# shifts that clang makes out of floating point, and FreePascal ends on (build_c.sh)
# (vcvttps2dq is Vorbis's own, for AVX2, which has shifts side by side)
if command -v objdump > /dev/null && objdump -d "$OUT"/lib/c/poacore.o | grep '[^v]cvttps2dq'; then
  echo "FAIL: poacore.c converts floats where it has none"; exit 1
fi
# the test finds the library by its rpath alone (no DYLD_LIBRARY_PATH: on
# macOS the install name a program records is @rpath/poa.dylib, not the
# path the library was built at)
RP=; case "$(uname -s)" in Linux) RP="-pthread -Wl,-rpath,$(dirname "$LIBF")" ;; Darwin) RP="-Wl,-rpath,$(dirname "$LIBF")" ;; esac
if [ "$(uname -s)" = Darwin ]; then
  ID=$(otool -D "$LIBF" | tail -1)
  [ "$ID" = "@rpath/poa.dylib" ] || { echo "FAIL: libpoa's install name is $ID"; exit 1; }
fi
# shellcheck disable=SC2086
${CC:-cc} -O2 -Ipas/lib pas/lib/test_lib.c -o "$OUT/lib/test_lib$EXE" "$LIBF" $RP
"$OUT/lib/test_lib$EXE" $LIBSET1 > "$OUT/lib/test1.txt" 2>&1 & L1=$!
"$OUT/lib/test_lib$EXE" $LIBSET2 > "$OUT/lib/test2.txt" 2>&1 & L2=$!
"$OUT/lib/test_lib$EXE" $LIBSET3 > "$OUT/lib/test3.txt" 2>&1 & L3=$!
"$OUT/lib/test_lib$EXE" $LIBSET4 > "$OUT/lib/test4.txt" 2>&1 & L4=$!
n=0; bad=
for l in $L1 $L2 $L3 $L4; do
  n=$((n + 1))
  wait $l || { cat "$OUT/lib/test$n.txt"; bad=1; }
  tail -1 "$OUT/lib/test$n.txt"
done
[ -z "$bad" ] || { echo "FAIL: libpoa's test"; exit 1; }
# with almost no memory: an error or a right result, never the process's
# end (macOS does not keep to the limit it sets: only that it runs)
LM=; case "$(uname -s)" in MINGW*|MSYS*) LM="-static -lpthread -lpsapi" ;; esac
# shellcheck disable=SC2086
${CC:-cc} -O1 -Ipas/lib pas/lib/test_lowmem.c -o "$OUT/lib/test_lowmem$EXE" "$LIBF" $RP $LM
"$OUT/lib/test_lowmem$EXE" -2 tests/ogg/vorbis_click.ogg tests/ogg/opus_16k_mono.opus > "$OUT/lib/lowmem.txt" 2>&1 ||
  { cat "$OUT/lib/lowmem.txt"; echo "FAIL: libpoa with almost no memory"; exit 1; }
tail -1 "$OUT/lib/lowmem.txt"
# 7-Zip 23 or later (not p7zip, whose IUnknown differs): a copy with the
# plugin in its Codecs folder (the same word size as the library), an
# archive written and extracted. Linux: 7-Zip's package; Windows: the
# 7-Zip installed (64-bit on the runners), and for a 32-bit library the
# 32-bit 7-Zip in SEVEN32 (CI's windows-x86 job unpacks one there: the
# Windows XP heap fault of 0.1.1 showed only in a 32-bit 7-Zip)
case "$LIBF" in
  *.dll) SEVEN="/c/Program Files/7-Zip"; SLIB=7z.dll
    [ -f "$SEVEN/$SLIB" ] || { S=$(command -v 7z 2> /dev/null) && SEVEN=$(dirname "$S"); } || SEVEN= ;;
  *.so) SEVEN=/usr/lib/7zip; SLIB=7z.so ;;
  *) SEVEN=; SLIB= ;;
esac
case "${CC:-} $FPC" in *-m32*|*i386*) SEVEN=${SEVEN32:-} ;; esac
if [ -z "$SEVEN" ] || [ ! -f "$SEVEN/$SLIB" ] || [ ! -f "$SEVEN/7z$EXE" ]; then
  echo "7-Zip: none of the library's word size here, not tried"
else
  Z="$OUT/7z"; rm -rf "$Z" "$OUT/7in" "$OUT/7x" "$OUT/a.7z"; mkdir -p "$Z/Codecs" "$OUT/7in" "$OUT/7x"
  cp "$SEVEN/7z$EXE" "$SEVEN/$SLIB" "$Z/"
  cp "$LIBF" "$Z/Codecs/"
  cp tests/ogg/* README.md "$OUT/7in/"
  "$Z/7z$EXE" i | grep -q '37F50 POA' || { echo "FAIL: 7-Zip does not list POA (37F50)"; exit 1; }
  # a fresh folder and -y: 7-Zip asks before replacing a file, and waits for
  # an answer that never comes (a rerun in the same tree hung that way); a
  # hang is a failure anyway, with the step (timeout where there is one)
  TO=; command -v timeout > /dev/null && TO="timeout 600"
  (cd "$OUT/7in" && $TO "../7z/7z$EXE" a -bso0 -bsp0 -m0=POA -m1=LZMA2 ../a.7z .) || { echo "FAIL: 7z a (exit $?)"; exit 1; }
  $TO "$Z/7z$EXE" x -y -bso0 -bsp0 -o"$OUT/7x" "$OUT/a.7z" || { echo "FAIL: 7z x (exit $?)"; exit 1; }
  for f in "$OUT"/7in/*; do
    cmp -s "$f" "$OUT/7x/$(basename "$f")" || { echo "FAIL: 7-Zip: $(basename "$f") does not come back"; exit 1; }
  done
  echo "7-Zip with the POA plugin: every sample back, $(wc -c < "$OUT/a.7z" | tr -d ' ') bytes"
fi

if [ -n "$POADEC" ]; then
  wait "$POADEC" || { cat "$OUT/poadec.txt"; echo "FAIL: the ZPAQL decoder"; exit 1; }
  tail -1 "$OUT/poadec.txt"
fi

# the .poa of every sample, hashed
D=$OUT/poas
rm -rf "$D"; mkdir -p "$D"
export D
printf '%s\0' tests/ogg/* | xargs -0 -P "$JOBS" -n 1 sh -c '"$OUT/poa" a -q --no-sync "$1" -o "$D/$(basename "$1").poa"' sh
python3 -c '
import hashlib, os, sys
d = sys.argv[1]
for n in sorted(os.listdir(d)):
    print(hashlib.sha256(open(os.path.join(d, n), "rb").read()).hexdigest(), n)
' "$D" > hash.txt
echo "hash.txt: $(wc -l < hash.txt) streams"
