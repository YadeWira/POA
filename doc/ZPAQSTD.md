# POA in zpaq-std: the poa1 codec

POA's plugin for [zpaq-std](https://github.com/YadeWira/zpaq-std) gives it
one codec for its codecs for specific formats (`-sa`, `-sae`, `-sat`):
**poa1**, for Ogg files with Vorbis audio.

Every block poa1 writes carries its decoder in ZPAQL, so **any zpaq reads
the archive**: zpaq-std without the plugin, or zpaq 7.15. The plugin is
needed only to write the archive and to read it faster.

## What poa1 takes

- An Ogg file whose streams are Vorbis, or other streams it keeps as bytes
  (Ogg Skeleton, Kate, unknown codecs, and any bytes before, between or
  after the pages).
- Each Vorbis audio packet is read down to its symbols and coded with POA's
  model, the same one as in POA's own format. Its headers go as bytes.
- The pages are rebuilt from the packets: their lacing, granule positions,
  sequence numbers and CRCs are predicted, so a normal file costs almost
  nothing beyond its audio.

poa1 **does not** take Ogg files with Opus, FLAC, Speex or Theora streams.
Those go as `-m`/`-ma` say; with `+rcmd`, zpaq-std uses the methods from
poa1's card. POA's own format (`poa a`) and libpoa (7-Zip) do take them.

Cover art is not recompressed in poa1 (in POA's own format it goes through
PJA or PPA): it travels inside the Vorbis comment header, as bytes.

## Files

| File | |
|---|---|
| `codecs/poa.so` | Linux |
| `codecs/poa.dll` | Windows, 64-bit zpaq-std |
| `codecs/poa32.dll` | Windows, 32-bit zpaq-std |
| `codecs/poa.dylib` | macOS |

zpaq-std loads them from the `codecs` folder next to its binary.

## Use

```
zpaq-std a music.zpaq music/ -sat:poa:poa1    # test archive: every block decoded twice
zpaq-std a music.zpaq music/ -sae:poa:poa1    # normal archive
zpaq-std x music.zpaq                         # with or without the plugin
```

With `-sat`, zpaq-std decodes every block both with the plugin and with
its ZPAQL, and compares them before writing it. A block that does not come
back, or that poa1 does not make smaller, goes as `-m` says.

## Numbers

45 Ogg Vorbis files from the corpus (9.6 MB, 2026-12-19, zpaq-std 2.23.0
`-sat`):

| | |
|---|---|
| poa1 | 82.7 % of the original |
| Compress (plugin) | about 300 KB/s |
| Extract (plugin) | about 300 KB/s |
| Extract (ZPAQL, libzpaq's JIT) | about 65 KB/s |

The ZPAQL decoder is 33 KB. zpaq-std puts several files poa1 takes in one
block (one segment each, up to 4 MB) so that the decoder travels once, and
a small file does not pay for it alone.

## The stream

poa1's stream is POA's coder (the same models as POA's format 3) without
the dictionary of Vorbis setups and without the covers, so that its
decoder fits in ZPAQL:

```
segment  = original size (u32 LE) + stream
stream   = 4 bytes + the arithmetic coder's bytes
  byte 0   the most channels of a Vorbis setup in the file
  byte 1   log2 of its largest block
  byte 2   log2 of the H words the decoder needs ($3)
  byte 3   log2 of the M bytes ($4)
```

The decoder's config is `comp 0 0 $3 $4 0`, with H and M from the plugin's
query for each block. Its sources are in `pas/plugin/zpaql/` (a subset of
Python), compiled by `tools/zpaql/gen_poadec.py` with zpaqlc (from PJA,
MIT) into `pas/plugin/poa1zpaql.inc`.

**poa1 is frozen**: its stream and its decoder do not change. A better
model is a new codec name, and poa1 stays in the plugin to read what it
wrote.

## Building

```
sh pas/plugin/build.sh <out dir>          # -> poa.so (poa.dll, poa.dylib)
python3 tools/zpaql/gen_poadec.py         # after changing pas/plugin/zpaql/
python3 tools/zpaql/gen_poadec.py --check
```

## Testing

```
build/tests/test_poa1 -seg <dir> tests/ogg/*         # the stream, round trip
python3 tools/zpaql/test_poadec.py <dir> tests/ogg/vorbis_click.ogg ...
zpaq-std a test.zpaq <files> -sat:poa:poa1           # every block, with libzpaq
```

`test_poadec.py` runs the decoder in a Python ZPAQL interpreter, so it is
slow (about 2 minutes for a 4 KB file). CI runs it on the two smallest
samples; `-sat` checks real files.
