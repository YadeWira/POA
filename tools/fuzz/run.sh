#!/bin/sh
# AFL++ (frida mode) on pas/tests/fuzz_poa.pas: README.md
set -e
cd "$(dirname "$0")/../.."
OUT=${1:?usage: AFL=<AFLplusplus> run.sh OUT [SECONDS]}
T=${2:-7200}
: "${AFL:?AFL: the folder AFL++ was built in}"
mkdir -p "$OUT/u" "$OUT/c" "$OUT/seed-d" "$OUT/seed-e"
OUT=$(cd "$OUT" && pwd)
# the C objects of the build, POA's own with its index checks on
cp build/c/*.o "$OUT/c/"
sh pas/build_c.sh "$OUT/c" -DPOA_CHECK
fpc -O2 -g -gl -Fuvendor/pja/pas -Fivendor/pja/pas -Fuvendor/ppa/pas -Fivendor/ppa/pas \
    -Fo"$OUT/c" -Fupas -Fupas/plugin -Fipas/plugin -FU"$OUT/u" -o"$OUT/fuzz_poa" \
    pas/tests/fuzz_poa.pas > "$OUT/build.log" || { cat "$OUT/build.log"; exit 1; }
# seeds: samples of at most 64 KB (a run takes as long as its file)
find tests/ogg -type f -size -65k -exec cp {} "$OUT/seed-e/" \;
for f in "$OUT"/seed-e/*; do
  build/poa a -q -f --no-sync -o "$OUT/seed-d/$(basename "$f").poa" "$f" || true
done
export AFL_PATH="$AFL" AFL_SKIP_CPUFREQ=1 AFL_NO_UI=1 AFL_NO_AFFINITY=1 AFL_AUTORESUME=1
export AFL_I_DONT_CARE_ABOUT_MISSING_CRASHES=1
# the fork server at FuzzOne: past the units' initialization
AFL_ENTRYPOINT=0x$(nm "$OUT/fuzz_poa" | awk '/P\$FUZZ_POA_\$\$_FUZZONE/ {print $1}')
export AFL_ENTRYPOINT
one() {   # mode, seeds, number, timeout in ms
  if [ "$3" = 0 ]; then ROLE=-M; else ROLE=-S; fi
  "$AFL/afl-fuzz" -O -i "$OUT/$2" -o "$OUT/$1" $ROLE "$1$3" -t "$4" -m none -V "$T" \
    -- "$OUT/fuzz_poa" "$1" @@ > "$OUT/log-$1$3.txt" 2>&1 &
}
for i in 0 1 2 3 4 5; do one d seed-d $i 5000; done
for i in 0 1 2 3; do one e seed-e $i 10000; done
for i in 0 1; do one p seed-e $i 10000; done
wait
for s in "$OUT"/[dep]/*/fuzzer_stats; do
  echo "$(basename "$(dirname "$s")"): $(awk '/^(execs_done|saved_crashes|saved_hangs) / {printf "%s %s  ", $1, $3}' "$s")"
done
