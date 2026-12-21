# .poa files written by POA 0.5.0 (format 4)

`poa a` of the file of the same name in `tests/ogg`, as POA 0.5.0 wrote
it: FLAC frames, `flac_mono`, the kind format 4 codes in a new way (a
residual less what the residuals before it predict). Every other kind is
written as format 1, 2 or 3, byte for byte what `tests/poa1`,
`tests/poa2` and `tests/poa3` hold. Every later release extracts it byte
for byte: `.github/test.sh` checks it on every platform
(doc/STABILITY.md). Never rewrite it.
