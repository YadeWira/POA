#!/bin/bash
# The command line: exit codes, naming, refusals, --json, t, list, info,
# selftest, report, -n, --clean-temps. Exit 1 at the first failure.
set -u
HERE=$(cd "$(dirname "$0")/../.." && pwd)
POA=${POA:-$HERE/build/poa}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
cd "$W"
n=0
ok()   { n=$((n + 1)); echo "ok   $1"; }
fail() { echo "FAIL $1"; exit 1; }
rc()   { "$@" > out.txt 2> err.txt; echo $?; }
expect() { local want=$1 what=$2; shift 2; local got; got=$(rc "$@"); [ "$got" = "$want" ] && ok "$what (exit $want)" || { cat err.txt; fail "$what: exit $got, want $want"; }; }

cp "$HERE/tests/ogg/vorbis_click.ogg" a.ogg
cp "$HERE/tests/ogg/opus_16k_mono.opus" b.opus
echo "not ogg at all" > c.txt

expect 0 "a two files"             "$POA" a a.ogg b.opus
[ -f a.ogg.poa ] && [ -f b.opus.poa ] && ok "outputs named FILE.poa" || fail "outputs"
expect 1 "a refuses an existing output" "$POA" a a.ogg
expect 0 "a -f replaces it"        "$POA" a -f a.ogg
expect 1 "a refuses a non-Ogg file" "$POA" a c.txt
expect 2 "unknown command"         "$POA" zz a.ogg
expect 2 "unknown option"          "$POA" a --zz a.ogg
expect 2 "--cpu=avx2 refused"      "$POA" a --cpu=avx2 a.ogg
expect 0 "t"                       "$POA" t a.ogg.poa b.opus.poa
expect 0 "list"                    "$POA" list a.ogg.poa
expect 0 "info on Ogg and .poa"    "$POA" info a.ogg a.ogg.poa
expect 0 "x -o"                    "$POA" x a.ogg.poa -o back.ogg
cmp -s a.ogg back.ogg && ok "x gives the original" || fail "x output differs"
expect 1 "x refuses an existing output" "$POA" x a.ogg.poa -o back.ogg
head -c 300 a.ogg.poa > bad.poa
expect 1 "x of a truncated .poa"   "$POA" x bad.poa -o bad.ogg
[ ! -e bad.ogg ] && ok "nothing written for it" || fail "bad.ogg written"
expect 1 "t of a truncated .poa"   "$POA" t bad.poa
"$POA" t --json a.ogg.poa b.opus.poa > j.txt && python3 -c 'import json,sys; [json.loads(l) for l in open("j.txt")]' \
  && ok "--json lines parse" || fail "--json"
expect 0 "-n writes nothing"       "$POA" a -n -o dry.poa a.ogg
[ ! -e dry.poa ] && ok "no dry.poa" || fail "dry run wrote"
expect 0 "selftest"                "$POA" selftest
expect 0 "report without a file"   "$POA" report
expect 2 "report --with-file without a file" "$POA" report --with-file
touch .poa-tmp-99999-1
python3 -c 'import os,time; t=time.time()-7200; os.utime(".poa-tmp-99999-1",(t,t))'
expect 0 "--clean-temps"           "$POA" a -f --clean-temps a.ogg
[ ! -e .poa-tmp-99999-1 ] && ok "old temporary deleted" || fail "temporary left"
cp a.ogg s.ogg
expect 1 "a -f s.ogg -o s.ogg: the output is the input" "$POA" a -f s.ogg -o s.ogg
grep -q "s.ogg: is the input itself" err.txt && cmp -s a.ogg s.ogg && ok "refused, s.ogg untouched" || fail "s.ogg replaced"
"$POA" a -q s.ogg -o s.poa; cp s.poa s.poa.ref; ln -sf s.poa sl.ogg
# (Git Bash on Windows makes a copy, not a link: nothing to check there)
if [ -L sl.ogg ]; then
  expect 1 "x -f s.poa -o sl.ogg, a link to the input" "$POA" x -f s.poa -o sl.ogg
  grep -q "is the input itself (a link to it)" err.txt && cmp -s s.poa s.poa.ref && ok "refused, s.poa untouched" || fail "s.poa replaced"
else
  echo "  x -f s.poa -o sl.ogg, a link to the input: skipped (no symbolic links here)"
fi
# the input by another name: a hard link (NTFS has them too), and a linked
# folder (on Windows a junction). $1: x's output, $2: what it has to say
refused() {
  expect 1 "$1" "$POA" x -f "${@:4}"
  grep -q "$2" err.txt && cmp -s "$3" "$3.ref" && ok "refused, $3 untouched" || { cat err.txt; fail "$3 replaced"; }
}
linkdir() {
  if [ "${OS:-}" = Windows_NT ]; then cmd //c "mklink /J $2 $1" > /dev/null 2>&1; else ln -s "$1" "$2"; fi
}
if ln s.poa hard.ogg 2> /dev/null && [ s.poa -ef hard.ogg ]; then
  refused "x -f s.poa -o hard.ogg, a hard link to the input" "is the input itself (a link to it)" s.poa s.poa -o hard.ogg
else
  echo "  hard link to the input: skipped (none here)"
fi
mkdir real in1
linkdir real dl
if [ -d dl ]; then
  cp s.poa real/s.ogg; cp s.poa real/s.ogg.ref
  refused "x -f real/s.ogg -o dl/s.ogg, the input through a linked folder" "is the input itself (a link to it)" real/s.ogg real/s.ogg -o dl/s.ogg
  cp s.poa in1/s.ogg.poa
  refused "x -f onto another input, through a linked folder" "also an input of this run (a link to" real/s.ogg -th 1 in1/s.ogg.poa real/s.ogg --output-dir=dl
  rm -f real/*; cp a.ogg real/a.ogg
  expect 1 "a real/a.ogg dl/a.ogg: one output by two names" "$POA" a -f real/a.ogg dl/a.ogg
  grep -q "also the output of real/a.ogg in this run" err.txt && [ -f real/a.ogg.poa ] && ok "the first one is written, the second refused" || { cat err.txt; fail "two outputs, one file"; }
  expect 0 "a through a linked folder alone" "$POA" a -f dl/a.ogg
  if [ "${OS:-}" = Windows_NT ]; then cmd //c "rmdir dl"; else rm dl; fi
else
  echo "  linked folder: skipped (none here)"
fi
expect 2 "--threads 4 (a space): usage error" "$POA" a --threads 4 a.ogg
grep -q 'write --threads=4' err.txt && ok "it says to write --threads=4" || fail "--threads message"
expect 0 "--version"               "$POA" --version
echo "$n checks passed"
