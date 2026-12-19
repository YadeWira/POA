# .poa files written by POA 0.3.0 (format 3)

Each is `poa a` of the file of the same name in `tests/ogg`, as POA 0.3.0
wrote it: the three kinds format 3 is the first to model (Theora frames,
`theora_vorbis`; Speex packets, `speex_16k`; FLAC frames, `flac_mono`).
Every other kind is written as format 1 or 2, byte for byte what
`tests/poa1` and `tests/poa2` hold. Every later release extracts them byte
for byte: `.github/test.sh` checks it on every platform
(doc/STABILITY.md). Never rewrite them.
