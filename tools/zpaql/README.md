# tools/zpaql

poa1's ZPAQL decoder (the zpaq-std plugin's codec, doc/ZPAQSTD.md):

- `gen_poadec.py`: compiles `pas/plugin/zpaql/*.zl` into
  `pas/plugin/poa1zpaql.inc`; `--check` says whether that file is current.
- `test_poadec.py`: runs the decoder on segments written by
  `test_poa1 -seg` and compares with the originals.

`zpaqlc.py` (a compiler from a subset of Python to ZPAQL) and `zpaqlvm.py`
(a ZPAQL interpreter, libzpaq's semantics) come from
[PJA](https://github.com/YadeWira/PJA) (`tools/zpaql`, commit ccf7caf), MIT,
unchanged. Their documentation is in PJA's `tools/zpaql/README.md`.
