# .poa files written by POA 0.2.0 (format 2)

Each is `poa a` of the file of the same name in `tests/ogg`, as POA 0.2.0
wrote it: the 13 kinds of `tests/poa1`, and Opus SILK and hybrid frames
(`opus_16k_mono`, `opus_cover_jpeg`, `opus_silk_st_fec`,
`opus_hybrid_fec`), which format 2 is the first to model. Every later
release extracts them byte for byte: `.github/test.sh` checks it on every
platform (doc/STABILITY.md). Never rewrite them.
