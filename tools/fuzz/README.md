# Fuzzing POA with AFL++

`pas/tests/fuzz_poa.pas` is the harness: one file, one mode.

| mode | the file is | a bug is |
|---|---|---|
| `d` | a `.poa`, damaged | anything but "damaged" or a result |
| `e` | an Ogg file, damaged | an error, or a `.poa` that does not give it back |
| `p` | the same, through the zpaq-std plugin's stream | the same |

A bug ends in SIGABRT with its backtrace on stderr. The range checks are
on (no `POA_FAST`; `POA_CHECK` in `pas/poacore.c`).

FreePascal has no AFL instrumentation, so AFL++ runs the harness in frida
mode. Build AFL++ from source, with `frida_mode`:

    git clone --depth 1 https://github.com/AFLplusplus/AFLplusplus
    make -C AFLplusplus source-only NO_NYX=1
    make -C AFLplusplus/frida_mode

Then, after `sh build.sh`:

    AFL=/path/to/AFLplusplus sh tools/fuzz/run.sh OUT [SECONDS]

It starts 6 instances of `d`, 4 of `e` and 2 of `p`: 3 to 5 runs a second
each. The seeds are the samples of `tests/ogg` and their `.poa`. Damaged
input can ask for a lot of memory: run it under a cap, as in

    systemd-run --user --pipe -p MemoryMax=24G -p MemorySwapMax=0 ...

A saved case again, with its backtrace: `OUT/fuzz_poa d OUT/d/d0/crashes/id...`
