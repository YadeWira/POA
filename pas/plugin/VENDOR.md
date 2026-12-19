# POA: the zpaq-std plugin, codec `poa1`

POA (https://github.com/YadeWira/POA), commit `@COMMIT@`@TAG@. Only the
sources the plugin is built from, made by `tools/zpaqstd_tarball.sh`. MIT
(`LICENSE`); `NOTICE` has the third-party notes (libopus's range coder and
CELT/SILK tables, libtheora's and libspeex's stream layouts, libvorbis's
setup headers in POA's dictionary: all BSD, their licences in `doc/`; PJA
and PPA, MIT, same author, for cover art; PJA's ZPAQL compiler, MIT).
Nothing GPL: balrogg was only studied, none of its code is used.

## The codec

One codec, index 0 of `zpaqstd_codecs_v1` (and `zpaqstd_codec_v1`), ABI 1:

| codec | takes | stream | ZPAQL |
|---|---|---|---|
| `poa1` | an Ogg file with a Vorbis stream, whose every stream is Vorbis or one POA keeps as bytes (Skeleton, Kate, unknown); no Opus, FLAC, Speex or Theora stream; bytes before, between and after the pages ride as gaps | 4 bytes (most channels of a Vorbis setup, log2 of its largest block, `$3`, `$4`), then POA's coder: the pages rebuilt from the packets, each Vorbis audio packet read to its symbols and coded with POA's Vorbis model (as in POA's own format 3), headers and other packets as bytes; no Vorbis setup dictionary, no cover recompression | `POA1_ZPAQL` (`pas/plugin/poa1zpaql.inc`), @PCOMP@ bytes, `comp 0 0 $3 $4 0` |

- `query(ZS_QUERY_ZPAQL_ARGS)` gives `$3 | $4 << 8` from the stream's
  header: log2 of H in words and of M in bytes, worked out from the file
  as the decoder allocates them (`poa1stream.pas`), never less than it
  needs (H at most 2^26 words, M at most 2^28 bytes, or compress()
  refuses the file). `query(ZS_QUERY_SEGMENTS)` = 1 (the decoder starts
  afresh after each segment), `query(ZS_QUERY_WEIGHT)` = the file's size,
  `query(ZS_QUERY_GROUP_WEIGHT)` = 4 MiB.
- `zpaqstd_detect_v1`: 1 if poa1 takes the file, 2 for an Ogg file
  (`OggS` at its start) it does not take, 0 for anything else. By the bytes
  only; no global state.
- compress() refuses (ZS_ERR_DATA) a file poa1 does not take, one with a
  Vorbis header that does not read, or one needing a number of more than 32
  bits (the ZPAQL has 32-bit words). It does not verify: zpaq-std decodes
  every block.
- The ZPAQL is handed out as `ZS_DATA_ZPAQL_ARGS` only; `ZS_DATA_ZPAQL` is
  NULL.
- `poa1` is frozen from this release: its stream, what it takes and its
  ZPAQL byte for byte. A change to any is a new codec name; `poa1` stays in
  the plugin to read.
- The ZPAQL is compiled from `pas/plugin/zpaql/*.zl` (`cm.zl`, `side.zl`,
  `vorbis.zl`, `vbmodel.zl`, `poadec.zl`) by PJA's zpaqlc (pinned copy in
  `tools/zpaql`, PJA commit `ccf7caf`, opt=3) with
  `tools/zpaql/gen_poadec.py`; the `.inc` is committed and POA's CI checks
  it is current.
- The plugin links PJA's and PPA's C parts (`vendor/pja/pas/build_c.sh`,
  `vendor/ppa/pas/build_c.sh`), which POA's coder carries for cover art
  (poa1 does not use them). No library and no C runtime. On Windows it
  takes its memory from the process heap (`pas/poaheap.pas`).

## Building

FreePascal 3.2.2 and a C compiler for the same target. From this directory,
one target a call:

```sh
sh pas/plugin/build.sh out                                              # out/poa.so
FPC="fpc -Twin64 -Px86_64" CC=x86_64-w64-mingw32-gcc sh pas/plugin/build.sh out   # out/poa.dll
FPC="ppc386 -Twin32 -n -Fu<rtl>" CC=i686-w64-mingw32-gcc sh pas/plugin/build.sh out  # out/poa32.dll
FPC="ppc386 -n -Fu<rtl>" CC="gcc -m32" sh pas/plugin/build.sh out       # out/poa.so, 32 bits
FPC="ppca64 -n -Fu<rtl>" CC=aarch64-linux-gnu-gcc sh pas/plugin/build.sh out      # out/poa.so, arm64
```

`FPC` may carry its own options (units, `-n`); `FPCFLAGS` adds more.
zpaq-std loads `codecs/poa.so` (`codecs\poa.dll`) next to its binary.

## Checked (POA's commit above)

- POA's CI on Linux x64, x86 and arm64, Windows x64 and x86 and macOS
  arm64: the plugin builds; `test_poa1` (every test file through poa1's
  stream and back, the query within its limits); on Linux x64 the `.inc`
  current and the ZPAQL run (Python interpreter) on the smallest sample,
  alone and twice in one block.
- zpaq-std 2.23.0 `-sat:poa:poa1` (19/12/2026), every block decoded by the
  plugin and by the ZPAQL (libzpaq's JIT), and zpaq 7.15 extracting
  without the plugin, byte for byte:

| set | original | poa1 | ZPAQL decode |
|---|---|---|---|
| POA's 21 Vorbis test files, one block | 968 KB | 85.3% | 64 KB/s |
| 45 Ogg files of the corpus | 9.6 MB | 82.7% | 60–70 KB/s |
| one 21-minute file (libvorbis q10) | 56.4 MB | 76.8% | 43 KB/s |

  poa1 compresses at about 200 KB/s and the plugin decodes as fast. The 56
  MB file takes about 650 MB of memory in zpaq-std.

## SHA-256 of the files

`SHA256SUMS` beside this file.
