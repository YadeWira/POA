# .poa files written by POA 0.6.0 (format 5)

`poa a` of the files of the same name in `tests/ogg`, as POA 0.6.0 wrote
them: FLAC in Ogg (`flac_mono`), with a JPEG and a PNG cover
(`flac_covers`), a native `.flac` file (`flac_native`) and one after an
ID3 tag, with covers (`flac_native_id3`). Every other kind is written as
format 1, 2 or 3, byte for byte what `tests/poa1`, `tests/poa2` and
`tests/poa3` hold. Every later release extracts them byte for byte:
`.github/test.sh` checks it on every platform (doc/STABILITY.md). Never
rewrite them.
