# libpoa: POA as a library and a 7-Zip plugin

`libpoa` is one shared object (`poa.so`, `poa.dll`, `poa.dylib`) that does
two jobs, as PPA's `libppa` and PJA's `libpja` do (its shape, and their
code where the format does not differ):

- a **C library** (`pas/lib/poa.h`) for any program: one file in memory to
  a `.poa` and back, and a **filter** over a stream of any bytes;
- a **codec plugin for 7-Zip and 7-Zip-zstd**, the method `POA`, which is
  that filter.

POA's formats are not frozen before 0.9.0: a `.poa`, a filter stream or a
7-Zip archive a later release wrote may not open in an earlier one, which
then says so (`POA_E_VERSION`, 7-Zip's "Unsupported Method").

It is built from `pas/lib/`: `poalib.pas` (the library, its exports and
POA's codec), `poafilter.c` (the filter), `poa7z.c` (7-Zip's interfaces).
The C calls no library (the DLL has no C runtime); CI checks it with `nm`.

```sh
pas/lib/build.sh build/lib                                   # Linux: poa.so
CC=x86_64-w64-mingw32-gcc FPC="fpc -Twin64 -Px86_64" pas/lib/build.sh build/w64   # poa.dll
```

## The C interface

`poa.h` has it all; in short:

| function | what it does |
|---|---|
| `poa_version()` | `"poa 0.8.3"` |
| `poa_compress(in, size, &out, &out_size, threads)` | an Ogg file, or a native FLAC one (since 0.6.0) -> a `.poa` (the same format as the `poa` command), verified by decoding it back. `POA_E_NOT_TAKEN` when it is not Ogg or would not get smaller: the caller stores it its own way |
| `poa_decompress(in, size, &out, &out_size, max_size, threads)` | a `.poa` -> the original, checked against its size and BLAKE3-128. `max_size` caps the original (0: the library's own cap, 2 GiB) |
| `poa_filter_encode(read, ctx, write, ctx, threads)` | the filter (below) over a stream given by callbacks |
| `poa_filter_decode(...)` | its stream back |
| `poa_vorbis_compress(channels, rate, setup_crc32, setup, setup_size, block0, block1, packets, sizes, count, &out, &out_size, threads)` | Vorbis packets without Ogg (FMOD's FSB5, below) -> a `.poa` |
| `poa_vorbis_decompress(in, size, &packets, &packets_size, &sizes, &count, max_size, threads)` | that `.poa` -> the packets and their sizes |
| `poa_ima_compress(channels, data, size, &out, &out_size, threads)` | one sound of IMA ADPCM without a container (FMOD's FSB5, mode 7, below) -> a stream of POA's (since 0.8.0) |
| `poa_ima_decompress(in, in_size, &data, &size, max_size, threads)` | that stream -> the sound |
| `poa_free(p)` | frees what the library returned (never `free()`) |

Errors: `POA_E_DATA` (damaged, or not POA's), `POA_E_MEMORY` (out of memory,
over a cap, or a 32-bit processor without SSE2), `POA_E_READ`/`POA_E_WRITE` (a callback failed),
`POA_E_ARG` (a null pointer), `POA_E_VERSION` (a newer POA wrote it). Every
function may be called from several threads at once; no exception leaves
the library.

## Vorbis packets without Ogg (FMOD's FSB5)

Games keep Vorbis audio in their own containers: FMOD's FSB5 banks hold,
for each sound, its packets alone (each with a 16-bit length), with no
pages and no header packets, and name the setup header the sound was made
with by its CRC32. `poa_vorbis_compress` takes one sound that way:

- the packets one after another, and their sizes;
- the channels and the rate (FSB5's sample header);
- the setup: its bytes, or, with `setup_size` 0, its CRC32 (zlib's, over
  the whole packet, as in FSB5's `VORBISDATA` chunk), looked up in the 171
  setups POA knows: the 54 of its dictionary, which cost a sound almost
  nothing, and, since 0.8.4, 117 more of FMOD's (`pas/poasetups.pas`; the
  24 kHz mono of Unity games is one). Those are not in the dictionary,
  which is part of the format and does not change, so each sound's `.poa`
  holds its setup, about 2 KB: a sound under some 22 KB is rarely made
  smaller. A CRC32 it does not know is `POA_E_NOT_TAKEN`: the caller keeps
  the sound as it is;
- the block sizes, 0 for FMOD's (256 and 2048).

Inside, the packets go in an Ogg Vorbis stream (`pas/poavpk.pas`: an
identification header from those values, an empty comment header, the
setup, and pages with the granule positions POA predicts, so they cost
almost nothing), and that Ogg through POA. The result is an ordinary
`.poa`: `poa x` gives that Ogg, which plays. It is checked before it is
given: the Ogg holds the packets, and the `.poa` gives the Ogg back byte
for byte. `poa_vorbis_decompress` gives the packets and their sizes back;
the container (the sample headers, the 16-bit lengths, the names) stays
the caller's.

One call is one sound: each starts with an empty model, so many short
sounds gain less than one long one. Measured on five banks of a game
(452 sounds, 22.9 MB of Vorbis data, every sound back): 87 to 93 % of the
data, 88.4 % in all (0.7.0).

Between calls the library keeps the models of the sounds just coded, up to
16 of them (2 on 32 bits), about 21 MB each and never more than 27: making
them again took longer than a short sound. Any call to `poa_compress` or
`poa_decompress` leaves 2 of them; unloading the library, none. Load it
once: each thread that called it and is still alive when it is unloaded
loses up to some 2 MB of small blocks.

## IMA ADPCM without a container (FMOD's FSB5, mode 7)

Since 0.8.0. `poa_ima_compress` takes one sound as it is in the bank:
blocks of 36 bytes a channel, the channels' headers first (4 bytes each:
the first sample, the step's index, 0), then their nibbles, 4 bytes of
each channel in turn. `channels` is 1 or 2; with more, with bytes that are
not such blocks, or if nothing is gained, `POA_E_NOT_TAKEN`: the caller
keeps the sound as it is. Bytes after the last whole block come back too.

The result is not a `.poa` but a stream of its own (`pas/poaima.pas`),
with its version, the sound's size and a hash; only `poa_ima_decompress`
reads it, and a later version's is `POA_E_VERSION`. It is decoded and
compared before it is given, so compressing takes twice what decoding
does. A call takes some 16 MB, the sound twice and its stream, on the
caller's thread: for more speed, call it from several threads, a sound each
(`threads` changes nothing yet). Give `max_size` for a stream you do not
trust: that it is damaged is known at its end, after the work of the size
it claims, up to 2048 times its own.

Measured on the 229 banks of a game (212 of one channel, 17 of two;
24.6 MB): 59.6 % of the data, every sound back; `xz -9e` leaves 75 %. On
one thread, about 0.28 MB/s to compress and 0.56 MB/s to decompress.

## The filter

An archiver that puts many files into one stream (7-Zip's solid blocks)
cannot hand POA one file at a time. The filter takes the stream as it is,
finds the Ogg files inside it, recompresses each one (verified: it must
come back byte for byte), and passes **every other byte through
untouched**, so that the archiver's own compressor still sees them:

```
solid block ──► POA filter ──► [ raw bytes | Ogg as .poa | raw bytes | ... ] ──► LZMA2 ──► archive
```

### How it finds a file

A native FLAC file (since 0.6.0) by `fLaC` and its STREAMINFO block, then
its metadata blocks and frames, each read to its end with its CRCs, up to
where the next bytes are not a frame.

An Ogg file by its first page: `OggS`, version 0, with the flag that begins a logical
stream (BOS). Then it walks whole pages (a 27-byte header, the lacing, the
data), each with a CRC that matches, until every logical stream it began
has ended (EOS), or until the next bytes are not such a page. A false
signature inside other data has almost never a right CRC, so the search
goes on right after it. A file that POA does not take, that does not come
back, or that does not get smaller stays among the raw bytes, and so does
anything past 256 MiB. A chained file (one link after another) is found as
one file per link.

### The stream

```
"POAF" 01                 magic and version
records, each a tag byte:
  00 n bytes              n raw bytes (n a LEB128 number, 1 to 256 KiB)
  01 size n stream        a file of `size` bytes as a .poa of n bytes
                          (0 < n < size <= 256 MiB)
  FF                      the end
```

Tags 02 to FE are left for records of later releases: a decoder that meets
one stops with `POA_E_VERSION`, as it does at a filter version past its
own or at a `.poa` of a later format. Raw bytes go out in records of
256 KiB counted from the end of the last file written, so the stream is
the same however the input was read, and whatever the threads.

### Threads

Files go to a pool of threads as the filter finds them, up to eight per
thread (or 64 MiB) ahead of the oldest, which is written as soon as it is
done: reading, compressing and writing overlap, and extracting works the
same way. A file is coded on one thread; since 0.6.1, when there are
threads to spare (as `poa_compress` with `threads` above 1), it is checked
on another while it is written. None of this changes the stream.

## The 7-Zip plugin

Put the library in the `Codecs` folder next to 7-Zip: `7z.exe` on Windows
(7-Zip or 7-Zip-zstd), `7z` and `7z.so` on Linux. The library's build must
be 7-Zip's: the x64 `poa.dll` for 64-bit 7-Zip, the x86 one for 32-bit
7-Zip. `7z i` lists the method:

```
 1  ED     37F50 POA
```

```sh
7z a -m0=POA -m1=LZMA2 music.7z music/        # 7-Zip
7z a -m0=POA -m1=zstd  music.7z music/        # 7-Zip-zstd
7z x music.7z
```

A stream a newer POA wrote comes out of the plugin as "Unsupported Method"
for the block's files, and damaged data as "Data Error". **The archive
needs the plugin to be extracted**, in every 7-Zip that opens it. It works
with 7-Zip on Windows and with 7-Zip 23 or later on Linux and macOS; p7zip
(the old port, `7z` 16.02) builds its interfaces differently and does not
load it.

Measured on 25/12/2026 with 7-Zip 25.01 on Linux and POA 0.7.0, 8 threads,
on a mixed folder of 98 files (58 Ogg files, 73 MB, and 40 documents,
images, texts and programs; 97,331,954 bytes), every file extracted and
compared:

| | archive | of the input | write / extract |
|---|---|---|---|
| 7-Zip + POA (`-m0=POA -m1=LZMA2:d=64m -mmt=8`) | 64,163,003 | **65.92%** | 102.0 s / 39.1 s |
| 7-Zip alone (`-mx=9 -mmt=8`) | 78,453,748 | 80.60% | 20.4 s / 2.5 s |

The method ID, `03 7F 50`, is in the slot 7-Zip's `DOC/Methods.txt` keeps
for an experimental method; the family shares that slot by decades (PJA
`03 7F 0x`, PPA `1x`, PMPA `2x`, PRA `3x`, PAIA `4x`, POA `5x`), so that
every plugin can sit in the same `Codecs` folder. POA will move to an ID of
its own with 1.0.0 and stay able to read this one.

On Windows the library takes its memory from the process heap
(`pas/poaheap.pas`, PPA's `ppaheap.pas`, from PJA's `pjaheap.pas`), not
FreePascal's own: FreePascal 3.2.2's heap, in a DLL, deletes its lock when
the thread that loaded the DLL ends, and 7-Zip's file manager loads its
codecs from such a short-lived thread. Each block has 16 bytes to spare
after it, for FreePascal's reads a few bytes past the end of an array (PPA
found a 32-bit 7-Zip on Windows XP failing with "Data Error" without them).

Out of memory, a call returns `POA_E_MEMORY`, the process goes on and the
library works again once there is memory. FreePascal alone does not give
that: raising an error takes memory, a new thread's variables take memory,
and without it the run time ended the host (up to 0.7.1; ytool found it).
`pas/poalast.pas` keeps a few places in static data for the errors on their
way out and starts each thread only with room for its variables and, on
Windows, its stack. `pas/lib/test_lowmem.c` runs every call under limits
from nothing to enough. `poa_compress` gives an error or the same bytes as
ever (but for a cover of some hundred megapixels, kept as it is or in a
longer way where there is no room for it, as in a 32-bit process); the filter stores as it is a file it has no memory to recompress, so
that an archive does not fail for one. What stays possible, and rare: the
host's own threads taking the last memory in the instant between that
check and its use. On Windows do not call the library for the first time from a `DllMain`
(`poa_free` can be): it may be starting a thread, which needs the loader's
lock.

How it is made: 7-Zip's interfaces are C++ classes with only virtual
methods, which is a table of function pointers at the start of the object,
so `poa7z.c` builds them in plain C (`__stdcall` on 32-bit Windows). The
library exports `GetNumberOfMethods`, `GetMethodProperty`,
`CreateDecoder`, `CreateEncoder`, `CreateObject` and `GetModuleProp`.
CI builds the library on all six platforms, runs `test_lib`, and on Linux
and Windows x64 writes an archive of every sample through a real 7-Zip and
extracts it.
