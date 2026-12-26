# .poa files written by POA 0.7.0 (format 6)

`poa a` of the files of the same name in `tests/ogg`, as POA 0.7.0 wrote
them: Vorbis (mono, stereo, 5.1, chained, silence, noise, a sweep, two
covers), Opus (CELT, SILK and hybrid, with a cover), Theora (4:2:0, 4:2:2,
4:4:4, and a setup only the older model reads), Speex and FLAC (in Ogg and
native, with covers, 5.1). All 24 are format 6. A file with nothing for
a model, and a small one the older models do better, is written as an
earlier format: in `tests/ogg`, `vorbis_9ch.ogg` and `vorbis_amp33.ogg`
(format 1), `flac_24.flac` and `flac_24_bursts.flac` (format 5), which have
no file here. Every later release extracts the files of this folder byte for
byte: `.github/test.sh` checks it on every platform (doc/STABILITY.md).
Never rewrite them.
