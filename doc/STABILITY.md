# What does not change

POA's formats are **not frozen before 0.9.0**, as PJA's and PPA's were not
before theirs. Until then a release may change what it writes. What it may
not do is stop reading what a published release wrote: every `.poa`,
filter stream and 7-Zip archive a published POA wrote is read by every
later release. A change to what POA writes therefore comes with a new
format version, and the reader keeps the old one.

From 0.9.0 every format below is fixed. 1.0.0 is the release that brings
a 7-Zip method ID of POA's own, once 7-Zip gives one (until then the
experimental `03 7F 50`).

What may always change: speed, the encoder's choices, and the files POA
takes (more, never fewer). For the same file a later release may write
other bytes, in a format every later release reads. A release that meets a
version it does not know refuses it cleanly: `poa x` says "a .poa of
format 7, which this version does not read (it reads 1 to 6)", `POA_E_VERSION` in the library, "Unsupported Method" in 7-Zip;
it never reads it as something else.

## The `.poa` file

`pas/poaformat.pas` (its header comment). Magic `POA\x1A`, then the format
version (byte 4), the flags (byte 5: bit 0, stored), the original's size
(8 bytes, little-endian) and its BLAKE3-128 (16 bytes), then the coded
stream. A version past the
reader's is a newer POA's.

| format | written by | read by | what it holds |
|---|---|---|---|
| 1 | 0.1.0 | every release | the Ogg pages rebuilt from their packets; Vorbis audio packets through the Vorbis model (12 inputs, tables of 2^20); Vorbis headers against the dictionary `pas/poadict.inc`; Opus CELT frames through the Opus model, a repeated Opus packet as a reference; JPEG covers through PJA 0.9.15's stream 7 and PNG covers through PPA 0.7.3's stream; everything else as bytes |
| 2 | 0.2.0 | 0.2.0 and later | format 1, and SILK-only and hybrid Opus frames through the Opus model (their SILK layer read to its symbols, the CELT layer of a hybrid frame from band 17; a redundant CELT frame as bytes) where format 1 kept them as bytes |
| 3 | 0.3.0 | 0.3.0 and later | format 2, and Theora frames through the Theora model (`pas/poatheora.pas` reads a frame to its symbols with the codebooks of its stream's setup header; `pas/poathmodel.pas`, 8 inputs, tables of 2^20; the bytes after the symbols as bytes), and Speex packets through the Speex model (`pas/poaspeex.pas` reads a packet to its fields with the mode of its stream's header; `pas/poasxmodel.pas`, 8 inputs, tables of 2^20), and FLAC frames through the FLAC model (`pas/poaflac.pas` reads a frame to its fields and residuals, its CRCs worked out; `pas/poaflmodel.pas`, 8 inputs, tables of 2^20), where format 2 kept them as bytes |
| 4 | 0.5.0 | 0.5.0 and later | format 3, and a FLAC residual coded less what the residuals before it predict (`pas/poaflpred.pas`: two sign-sign LMS filters of 32 and 16 taps, a 3-tap filter over the first channel's residuals for the second channel of a stereo frame, one state per left, right, side, mid or channel, used while it makes the residuals shorter) |
| 5 | 0.6.0 | 0.6.0 and later | format 4, with another model for a FLAC residual (`poa_fl5_res` in `pas/poacore.c`: format 4's prediction plus a sign-sign LMS filter of 256 taps, one per signal, used while it helps; the bit length coded in steps from the running mean's, 5 contexts in tables of 2^18 and one mixer; the fields' tables 2^16), and the pictures of FLAC's metadata packets (a PICTURE block, or METADATA_BLOCK_PICTURE in the VORBIS_COMMENT block) taken apart as format 1 does those of Vorbis and Opus comments: a JPEG through PJA, a PNG through PPA (`pas/poacover.pas`). With header flag bit 1, a native FLAC file: one FLAC stream whose packets are the file's parts in order (`pas/poaflnat.pas`: up to the end of STREAMINFO, each metadata block, each frame, other bytes), and no pages |
| 6 | 0.7.0 | 0.7.0 and later | format 5, and Theora frames through another model (`pas/poath6.pas`, `pas/poath6*.h`): both sides rebuild the pictures as a Theora decoder does, and code each block, whole, from the blocks around it, itself when it was last coded, the DCT of its prediction and the pixels at its edges; 24 inputs (6 tables, of 2^12 to 2^16 lines by the file's size), 4 sets of weights that start from trained ones, a final mixer and an APM, all in 16-bit integers. A frame it cannot say is kept as bytes. Vorbis packets too (`pas/poavb6.pas`, `pas/poavb6*.h`): every class of a packet first, then the residue partition by partition with all its passes; the 8 packets most like it, by floors and classes, among the last 8192 (4 MB of them) say what each value may be; 32 inputs (5 tables of 2^14 lines, the book's own prior, 24 levels around the value), 3 sets of weights that start from trained ones and 3 APMs. Opus frames too (`pas/poaop6.pas`, `pas/poaop6*.h`): the energy and the shape of each band of a CELT frame are rebuilt from its symbols, in integers, and say what the next angles, energies and pulses may be, with what came last at the same place; a pulse has 16 inputs, 24 where the sound comes again as it was, 2 sets of weights and an APM; its sign, 8: the other half's, the place, the signs before it, the last time's (after a band as it was, those of the time it came before). A band that comes again as it was turns those inputs on. The tables have 2^18 counters. SILK's symbols are predicted from the last frame's gains, spectrum, pitch and pulses; an LBRR frame's, from the frame it repeats. FLAC frames of up to 24 bits too (`pas/poafl6.pas`, `pas/poafl6.h`): the sound itself is predicted, from left and right, by least squares over the last 24 samples of both (32 of a channel alone), four LMS stages (1024, 256, 32 and 16 samples) over what that leaves, and FLAC's own prediction, joined by a small least squares; the residual, the partitions and the Rice parameters follow from the samples; the model goes on from one stream to the next of the same channels and depth; a repeat of the last 4 million samples (64 MB of them at most) and a channel that is another's copy are said as such. A flag a frame says whether it goes through this model or format 5's, which the encoder takes where most residuals are zero or of few values. Speex packets too (`pas/poasx6.pas`, `pas/poasx6*.h`): the low band's excitation is rebuilt from the fields, roughly and in integers, and says how the next pitch, gains and codebook indices may be; an index also sees the ones at its place in the last two frames; 6 contexts, tables of 2^14 to 2^20 by the file's size with four decisions to a line, the field that followed the last time the 12 before it were the same (of the last four times as many as a table has places), 2 sets of weights and an APM. A stream whose setup either reader refuses is written as format 3 (Theora) or 1 (Vorbis) has it |

From 0.2.1 a file is written in the oldest format that holds it: one
without SILK or hybrid Opus packets is format 1, byte for byte what 0.1.0
writes, and 0.1.0 opens it (0.2.0 wrote format 2 for every file). From
0.3.0, a file with a Theora stream whose headers POA reads, a Speex
stream whose header it reads or a FLAC stream whose STREAMINFO it reads,
is format 3;
any other is written as before (format 1 or 2), byte for byte. From
0.5.0, a file with a FLAC frame that goes through the FLAC model is
format 4; any other as before (format 1, 2 or 3), byte for byte. From
0.6.0, a native FLAC file, and an Ogg one with a FLAC stream whose
STREAMINFO POA reads, is format 5; any other as before (format 1, 2 or
3), byte for byte. From 0.7.0, a file with a Theora or Vorbis stream whose
headers format 6's readers take, with an Opus frame that goes through the
model, with a FLAC stream of up to 24 bits, or with Speex packets, is
format 6; any other as before (format 1, 3 or 5), byte for byte. Formats 2 and 4 are read, and no longer
written. The older Theora and Vorbis models are written for the setups those
readers refuse, and the older FLAC one for deeper samples and the frames
named above; all the older models, Opus's too, are also written for every
stream of a file with FLAC or Speex that is kept in format 5 or 3 by the
rule that follows. A
file of up to 256 KB with FLAC frames or Speex packets is coded as format 5
has it as well (3 without FLAC), and the smaller of the two is kept; so is a
longer one with FLAC frames whose first 256 KB come out smaller that way, or
that would be stored.

A format's dictionary (`pas/poadict.inc`), its models (contexts, tables,
mixers, APMs and their constants, bit for bit) and the vendored PJA and
PPA streams it holds are part of it: changing any of them is a new
format, and the old one keeps decoding as it did.

`tests/poa1/` holds 13 files written by 0.1.0, one per kind of stream
(Vorbis mono, 5.1 and chained, with JPEG and PNG covers, silence; Opus
CELT, with a cover; FLAC, Speex, Theora); `tests/poa2/` holds 15 written
by 0.2.0 (the same, and Opus SILK and hybrid); `tests/poa3/` holds 3
written by 0.3.0 (Theora, Speex and FLAC, which format 3 is the first to
model); `tests/poa4/` holds the FLAC one as 0.5.0 wrote it (format 4);
`tests/poa5/` holds 4 written by 0.6.0 (FLAC in Ogg, with covers, native,
native after an ID3 tag); `tests/poa6/` holds 24 written by 0.7.0 (every
kind of stream, format 6). `.github/test.sh` extracts
each on the six platforms and compares it with its original. A later
format adds its own folder and keeps these.

## libpoa's filter stream

`doc/LIBRARY.md`, "The stream". Its version byte, and each record's type,
follow the same rule: what 0.1.0 writes is read by every later release; a
later version or record type is refused as `POA_E_VERSION`.

## `poa_vorbis_*`

The `.poa` of `poa_vorbis_compress` is an ordinary `.poa` of an Ogg Vorbis
stream (`pas/poavpk.pas`), read as any other. `poa_vorbis_decompress`
gives back the audio packets of the one stream it holds, after its three
header packets: that rule, and the meaning of the function's arguments,
do not change.

## `poa_ima_*`

The stream of `poa_ima_compress` has a version byte (1 in 0.8.0): what a
release writes is read by every later one; a later version is refused as
`POA_E_VERSION`.

## zpaq-std's poa1

The zpaq-std plugin's codec `poa1` (`doc/ZPAQSTD.md`) is **frozen from
0.4.0**, already before 0.9.0, as the family's zpaq-std codecs are: its
stream, the files it takes and its ZPAQL decoder (`pas/plugin/poa1zpaql.inc`)
stay byte for byte, because every block of a zpaq archive carries the
decoder that reads it. A better model, or more files taken, is a new codec
name; `poa1` stays in the plugin, so that archives it wrote keep
extracting with or without the plugin.

## The command line

`doc/CLI.md`: the commands, the options and the exit codes (0, 1, 2, 3)
are the family's. An option may be added; one that exists keeps its
meaning.
