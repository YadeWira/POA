# POA

**packOGG Algorithm**: lossless recompression of **Ogg** and **FLAC** files (Vorbis,
Opus, FLAC, Speex, Theora), in FreePascal, with C from the vendored PJA
and PPA; no libraries. A new member of the pack-algorithm family: a codec
and format of its own, smaller and verified before anything is written.

| Component | Status |
|---|---|
| CI | [![CI][ciBadge]][ciLink] |
| Latest release | [![Release][relBadge]][relLink] |

```sh
poa a song.ogg           # -> song.ogg.poa, about 21% smaller (Vorbis)
poa x song.ogg.poa       # -> song.ogg, the same file byte for byte
```

The original comes back **byte for byte**, and nothing is written under an
output's name unless it verified: compressing decompresses the result and
compares it with the input before writing, and extracting checks the size
and the BLAKE3 hash stored in the `.poa`.

The formats freeze at 0.9.0; until then a release may write a newer
format, but every `.poa` and 7-Zip archive a published release wrote opens
in every later one ([doc/STABILITY.md](doc/STABILITY.md)).

POA belongs to a family of recompressors that share that rule: the original
comes back byte for byte, and nothing is written unless it verified.

| Sibling | Formats | Successor of |
|---|---|---|
| [PJA](https://github.com/YadeWira/PJA) | JPEG, JPEG-LS and JPEG 2000 | [packJPG](https://github.com/YadeWira/packJPG) |
| [PMPA](https://github.com/YadeWira/PMPA) | MPEG audio (MP1, MP2, MP3) | [packMP3](https://github.com/YadeWira/packMP3), [packMP2](https://github.com/YadeWira/packMP2) |
| [PRA](https://github.com/YadeWira/PRA) | raster images (PNM, BMP, TIFF, PSD, HDR, ...) | [packPNM](https://github.com/packjpg/packPNM) |
| [PPA](https://github.com/YadeWira/PPA) | the PNG family (PNG, APNG, MNG, JNG) | [packPNG](https://github.com/YadeWira/packPNG) |
| [PAIA](https://github.com/YadeWira/PAIA) | animated images (GIF, WebP, FLI/FLC, ANI, ...) | (new) |
| **POA** | Ogg (Vorbis, Opus, FLAC, Speex, Theora) | (new) |
| [PDA](https://github.com/YadeWira/PDA) | documents (PDF, Office, OpenDocument, EPUB, CHM, ...) | (new) |
| [PZA](https://github.com/YadeWira/PZA) | deflate streams: zip, gzip, zlib | packZIP |
| [PEA](https://github.com/YadeWira/PEA) | executables (PE, ELF, Mach-O), UPX-packed or not | (new) |
| [PTA](https://github.com/YadeWira/PTA) | GPU block-compressed textures (BC1 to BC5, BC7) | (new) |
| [PM4A](https://github.com/YadeWira/PM4A) | M4A/MP4 audio (ALAC; AAC planned) | (new) |

| Cousin | What it does | Why a cousin |
|---|---|---|
| [PLZO](https://github.com/YadeWira/plzo) | LZO: a compressor (LZO1X) and a recompressor of LZO streams (lzop, kernels and initramfs, squashfs, ...) | a clean-room LZO, byte for byte with LZO 2.10; not a pack* successor |

## What it handles

- **The Ogg container**, whatever is inside: pages rebuilt from their
  packets (a few bits a page), chained and interleaved streams, wrong
  CRCs, streams cut short, bytes between pages.
- **Vorbis**: every audio packet read down to its symbols and coded, whole,
  from the packets most like it; the headers against a dictionary of
  libvorbis's setups. 73 to 90% of a file at normal quality.
- **Opus**: every frame read down to its symbols, with libopus's bit
  allocation, and its spectrum rebuilt to say what comes next. CELT
  (music): 87 to 95% of real music. SILK and hybrid (speech): 20 speech
  files to 77.20%.
- **Cover art** of Vorbis, Opus and FLAC streams: a JPEG through
  [PJA](https://github.com/YadeWira/PJA)'s codec, a PNG through
  [PPA](https://github.com/YadeWira/PPA)'s (a Vorbis file with a 17.6 KB
  JPEG cover: 60%).
- **Theora** video: the pictures rebuilt as a decoder does, each block
  coded from what is around it and what it was: 13 videos (47.8 MB) to
  67.98%, where 7-Zip `-mx=9` gives 89.5%.
- **Speex** voice: each packet read to its fields (LSP, pitch, gains,
  codebook indices, in every layer), the voice's excitation rebuilt to say
  what they may be: 4 files (6.3 MB) to 75.82%.
- **FLAC**, in Ogg and native `.flac` files: each frame read to its fields
  and residuals (its CRCs worked out, not stored), each sample against
  what a stack of adaptive filters expects: 24 `.flac` files of music and
  voice, 8 to 24 bits (79.4 MB), to 90.52%; audio that repeats exactly,
  far lower.

A file POA does not make smaller is stored as it is (30 bytes larger); a
file that is neither Ogg nor FLAC is refused. `poa info` says what POA does with a
file ([details][wHandles]).

## Install

From the [latest release][relLink]: Linux (x86-64, x86, arm64; glibc 2.34 or
later), Windows (x64 on 7 and later, x86 on XP and later, checked in VMs;
32-bit x86 needs a processor with SSE2) or macOS (Apple silicon: built and
tested in CI only, not tried on a real Mac); a `.poa` made on one opens on any
other ([installing][wInstall], [platforms][wPlat], [the manual](doc/CLI.md)).

```sh
poa a *.ogg *.opus --output-dir=packed   # compress many
poa x packed/*.poa -o restored/          # and back
poa list packed/*.poa                    # sizes and hashes
```

## Against other compressors

POA 0.7.0 against [balrogg](https://github.com/iczelia/balrogg) 1.7.4
(f7f2ca7), the other lossless recompressor of Ogg Vorbis and Opus, at its
default effort (`-8`) and its highest (`-20`), and xz and zstd for
reference; one file at a time on one thread, each set's whole output
against its input, every file extracted and compared (25/12/2026, Xeon
E5-2697A v4 without turbo, other work on it; [details][wComp]).

| set | files | size | POA 0.7.0 | balrogg `-8` | balrogg `-20` | xz `-9e` | zstd `-19` |
|---|---|---|---|---|---|---|---|
| Vorbis | 45 | 9.9 MB | **79.09%** | 83.31% | 79.65% | 98.55% | 98.49% |
| Opus (music, speech, tones) | 11 | 7.7 MB | **86.39%** | 92.58% | 87.64% | 95.39% | 95.24% |
| Opus speech (SILK and hybrid: WhatsApp, Discord, Telegram, the RFC 6716 test vectors, libopus at 8 to 16 kb/s) | 20 | 1.8 MB | **77.20%** | 81.80% | 79.10% | 90.45% | 89.95% |

| time, one thread | POA | balrogg `-8` | balrogg `-20` |
|---|---|---|---|
| Vorbis: compress / extract | 38.4 / 19.4 s | **6.9 / 6.6 s** | 191.3 / 187.4 s |
| Opus: compress / extract | 33.0 / 13.9 s | **2.7 / 2.5 s** | 90.5 / 87.4 s |
| Opus speech: compress / extract | 10.3 / 4.5 s | **1.1 / 1.0 s** | 12.5 / 11.9 s |

POA is the smallest of the three on every set: 0.6 to 1.9 points below
balrogg's highest effort (`-20`), in 20 to 83% of its time to compress and
10 to 38% to extract. Against its default (`-8`) it is 4.2 to 6.2 points
smaller and 3 to 12 times slower. Its models cost as much to decode as to
code (about 660 KB/s of Vorbis to extract on one thread), and `poa a` also
extracts, to verify: with a second thread to spare it does so while it
codes, and `--no-verify` leaves it out. These are 0.7.0's times: 0.8.1 takes
11 to 33% less to compress these three sets and 8 to 21% less to extract, for
the same `.poa`.

## Safe by design

POA's first rule is that the original comes back byte for byte, or nothing
is written. Against balrogg on the same files, 18/12/2026 ([how][wSafe]):

| | POA | balrogg 1.7.4 |
|---|---|---|
| single-bit flips in the compressed file (1,200 over 3 Vorbis files): a wrong file given back without an error | **0** (all refused) | **0** (all refused) |
| stores a check of the original | **BLAKE3-128** and the size | CRC-32C and the size |
| decompresses its output and compares it before writing it, by default | **yes** | not that its documentation says |
| damaged streams in CI, every platform | about 700, each refused or decoded without a crash | |
| killed while writing: a partial file under the output's name | **no** (a temporary, renamed when complete and on the disk) | |
| writes over its own input with `-f` | **no** | |
| written promise that its files keep opening | **yes** ([STABILITY](doc/STABILITY.md)) | no |

It is design: a stored hash and size, a decode-and-compare before writing,
a temporary renamed only when complete and on the disk, a clean refusal of
what it does not understand. It does not repair a damaged `.poa` (keep
backups) or authenticate it (the hash catches accidents).

## Against archivers

One archive of a mixed folder (58 Ogg files of a sample corpus, 73 MB,
and 40 documents, images, texts and programs, 24 MB), 8 threads, every
file extracted and compared: 7-Zip 25.01 with POA 0.7.0's plugin
(`-m0=POA -m1=LZMA2`), 7-Zip alone (`-mx=9`) and zpaq 7.15 (`-m5`)
(25/12/2026).

| | 7-Zip + POA | 7-Zip `-mx=9` | zpaq `-m5` |
|---|---|---|---|
| size (97.3 MB in) | **64.16 MB (65.92%)** | 78.45 MB (80.60%) | 76.79 MB (78.90%) |
| write / extract | 102.0 / 39.1 s | **20.4 / 2.5 s** | 417.5 / 326.5 s |

7-Zip with POA's plugin is 18.2% smaller than 7-Zip alone and 16.4%
smaller than zpaq's slowest method. Most of the Ogg bytes of this folder
are Theora video (48 of 73 MB).

## In 7-Zip and zpaq-std

**7-Zip** and [7-Zip-zstd](https://github.com/mcmilk/7-Zip-zstd): put
`libpoa`'s `poa.dll` (or `poa.so`; in each release, x64 for 64-bit 7-Zip,
x86 for 32-bit) in the `Codecs` folder next to 7-Zip, and

```sh
7z a -m0=POA -m1=LZMA2 music.7z music/      # 7-Zip-zstd: -m1=zstd
```

(in 7-Zip's window: **Parameters** `0=POA 1=LZMA2`). POA goes first in the
chain as a filter: it recompresses the Ogg files of the solid block and
passes every other byte on. Extracting needs the plugin too ([details][wLib]).
The same library is a C API (`poa.h`) for any program, also for Vorbis
packets without Ogg, as games keep them in FMOD's FSB5 banks
(`poa_vorbis_*`: 452 sounds of a game, 88.4% of their data), and for
their IMA ADPCM (`poa_ima_*`: 229 sounds of another, 59.6%).

**[zpaq-std](https://github.com/YadeWira/zpaq-std)** (since 0.4.0): put
the `poa.so` (`poa.dll`; `poa32.dll` for a 32-bit zpaq-std) of
`poa-<version>-zpaqstd-<platform>` in the `codecs` folder next to zpaq-std,
and

```sh
zpaq-std a music.zpaq music/ -sae:poa:poa1   # -sat: every block also decoded by its ZPAQL
```

Its codec, **poa1**, takes Ogg files with Vorbis audio (no Opus, FLAC, Speex or
Theora: those go as `-m` says) with the Vorbis model of POA's format 1, not
format 6's. Every block carries poa1's decoder in ZPAQL (33 KB), so zpaq-std
without the plugin, and zpaq 7.15, extract the archive too, at about 65 KB/s.
45 Ogg files of the corpus (9.6 MB): 82.7% ([details](doc/ZPAQSTD.md),
[wiki][wPlugin]).

## Reporting a bug

```sh
poa report song.ogg -o report.txt   # what happened, on which machine
```

A plain-text report (POA's build, the system, the command line, the
file's size, hash and structure; no audio, comment text or folder names)
and a link that opens a [new issue][issues] with it filled in;
`--with-file` puts a copy of the file beside it ([details][wBugs],
[doc/CLI.md](doc/CLI.md#checking-and-reporting)). A bug exits with 3.

## More

The [wiki][wiki]: [benchmarks][wComp], [the library and 7-Zip
plugin][wLib], [building][wBuild], [how it works][wHow], the [source
layout][wLayout], [FreePascal pitfalls][wFpc], [releases][wRel]. In doc/:
[CLI.md](doc/CLI.md), [LIBRARY.md](doc/LIBRARY.md),
[STABILITY.md](doc/STABILITY.md).

## Building

FreePascal 3.2.2 and a C compiler (gcc or clang); no libraries:

```sh
./build.sh                       # build/poa and build/tests/*
sh pas/lib/build.sh build/lib    # libpoa and the 7-Zip plugin
sh .github/test.sh               # every test, as CI runs them
```

## License

MIT, see `LICENSE`. The Opus range coder and CELT tables follow libopus
(BSD), the Vorbis dictionary holds setups written by libvorbis (BSD), and
cover art goes through PJA and PPA; see `NOTICE` for those and other
credits. balrogg was studied as a reference only: no code of it is used.

[ciBadge]: https://github.com/YadeWira/POA/actions/workflows/ci.yml/badge.svg "Continuous Integration"
[ciLink]: https://github.com/YadeWira/POA/actions/workflows/ci.yml
[relBadge]: https://img.shields.io/github/v/release/YadeWira/POA "Latest release"
[relLink]: https://github.com/YadeWira/POA/releases/latest
[issues]: https://github.com/YadeWira/POA/issues
[wiki]: https://github.com/YadeWira/POA/wiki
[wComp]: https://github.com/YadeWira/POA/wiki/Benchmarks
[wSafe]: https://github.com/YadeWira/POA/wiki/Safety-and-robustness
[wHandles]: https://github.com/YadeWira/POA/wiki/What-POA-handles
[wInstall]: https://github.com/YadeWira/POA/wiki/Installing
[wPlat]: https://github.com/YadeWira/POA/wiki/Platforms
[wLib]: https://github.com/YadeWira/POA/wiki/Library-and-7-Zip
[wPlugin]: https://github.com/YadeWira/POA/wiki/The-zpaq-std-plugin
[wBuild]: https://github.com/YadeWira/POA/wiki/Building
[wHow]: https://github.com/YadeWira/POA/wiki/How-it-works
[wLayout]: https://github.com/YadeWira/POA/wiki/Source-layout
[wFpc]: https://github.com/YadeWira/POA/wiki/FreePascal-pitfalls
[wRel]: https://github.com/YadeWira/POA/wiki/Releases
[wBugs]: https://github.com/YadeWira/POA/wiki/Reporting-bugs
