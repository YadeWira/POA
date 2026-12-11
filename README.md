# POA

**packOGG Algorithm**: lossless recompression of **Ogg** files (Vorbis,
Opus, FLAC, Speex, Theora), in FreePascal; no
libraries. A new project of the
[pack-algorithm family](https://github.com/YadeWira/PJA): it has its own
codec and format, and every file is verified before anything is written.

**Status: early development.** There is no release yet and the format
still changes. What works today:

- the Ogg container (pages, CRCs, logical streams, chained files, junk
  between pages) is rebuilt byte for byte from the packets;
- Vorbis audio packets are read down to their symbols and coded with a
  context-mixing model; Vorbis headers are predicted from a dictionary of
  libvorbis setups;
- cover art in Vorbis and Opus comment headers (METADATA_BLOCK_PICTURE) is
  taken out of its base64; a JPEG picture goes through PJA and a PNG through
  PPA (both vendored): a Vorbis file with a 17.6 KB JPEG cover went from
  55.93% to 30.26%;
- the other codecs (Opus, Speex, FLAC, Theora) are coded as bytes for now;
- libpoa (`pas/lib/poa.h`) is POA as a C library and, in the same file, a
  7-Zip plugin: the method `POA` (`7z a -m0=POA -m1=LZMA2 music.7z music/`),
  see [doc/LIBRARY.md](doc/LIBRARY.md).

Vorbis, measured on 11/12/2026 against balrogg 1.7.4 (f7f2ca7) at several
effort levels, on the 45 Vorbis files of our test sets that both take
(9,867,467 bytes), one file at a time on one thread:

| Tool | Output | Of the input | Time |
|---|---|---|---|
| balrogg `-1` | 8,402,298 | 85.15% | 3.0 s |
| balrogg `-8` (its default) | 8,220,626 | 83.31% | 8.6 s |
| balrogg `-14` | 8,167,382 | 82.77% | 10.9 s |
| balrogg `-20` | 7,859,100 | **79.65%** | 220.8 s |
| POA `a --no-verify` | 8,228,743 | 83.39% | 31.8 s |
| POA `a` (verifies before writing) | 8,228,743 | 83.39% | 66.0 s |

POA is about where balrogg's default is in size, and 3.7 times slower;
balrogg's highest effort is 4.4% smaller than POA. balrogg refuses 4 more
files of the set (old 2001 encoders); POA takes them (70-89%).

| Sibling | Formats | Successor of |
|---|---|---|
| [PJA](https://github.com/YadeWira/PJA) | JPEG, JPEG-LS and JPEG 2000 | [packJPG](https://github.com/YadeWira/packJPG) |
| [PMPA](https://github.com/YadeWira/PMPA) | MPEG audio (MP1, MP2, MP3) | [packMP3](https://github.com/YadeWira/packMP3), [packMP2](https://github.com/YadeWira/packMP2) |
| [PRA](https://github.com/YadeWira/PRA) | raster images (PNM, BMP, TIFF, PSD, HDR, ...) | [packPNM](https://github.com/packjpg/packPNM) |
| [PPA](https://github.com/YadeWira/PPA) | the PNG family (PNG, APNG, MNG, JNG) | [packPNG](https://github.com/YadeWira/packPNG) |
| [PAIA](https://github.com/YadeWira/PAIA) | animated images (GIF, WebP, FLI/FLC, ANI, ...) | (new) |
| **POA** | Ogg (Vorbis, Opus, FLAC, Speex, Theora) | (new) |

## Building

FreePascal 3.2.2 or later, no libraries:

    ./build.sh                       # build/poa and build/tests/*
    build/poa a file.ogg             # -> file.ogg.poa (verified before writing)
    build/poa x file.ogg.poa -o out.ogg
    pas/tests/corpus.sh tests/ogg/*  # round trip of the test samples

## License

MIT (see [LICENSE](LICENSE)); third-party credits in [NOTICE](NOTICE).
