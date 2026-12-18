# .poa files written by POA 0.1.0 (format 1)

Each is `poa a` of the file of the same name in `tests/ogg`, as POA 0.1.0
wrote it: Vorbis (mono, 5.1, chained, with JPEG and PNG cover art, a
silent stream), Opus (CELT, with a cover), FLAC, Speex and Theora in Ogg.
Every later release extracts them byte for byte: `.github/test.sh` checks
it on every platform (doc/STABILITY.md). Never rewrite them.
