#!/usr/bin/env python3
"""poa1's ZPAQL decoder (pas/plugin/poa1zpaql.inc) run on segments: each
must give back its file byte for byte; then the first two as segments of
one block, as zpaq-std groups them (the decoder starts afresh after each;
with one file, that file twice).

    test_poadec.py <segment dir> <file> ...

The segments and their query ($3 | $4 << 8 in <name>.args) come from
pas/tests/test_poa1 -seg <segment dir>: the decoder runs with exactly the H
and M the plugin asks for. Slow (the interpreter is Python, about 2
minutes for a 4 KB file): CI gives it the smallest samples; zpaq-std -sat,
with libzpaq's JIT, checks every block of real files."""
import os, re, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import zpaqlvm

REPO = os.path.dirname(os.path.dirname(HERE))


def config():
    inc = open(os.path.join(REPO, 'pas', 'plugin', 'poa1zpaql.inc')).read()
    return ''.join(m.replace("''", "'") + '\n' for m in re.findall(r"^    '(.*)'#10", inc, re.M))


def main():
    segdir, files = sys.argv[1], sys.argv[2:]
    cfg = config()
    fails = 0
    loaded = []
    for f in files:
        n = os.path.join(segdir, os.path.splitext(os.path.basename(f))[0])
        a = int(open(n + '.args').read())
        seg, ref = open(n + '.seg', 'rb').read(), open(f, 'rb').read()
        loaded.append((f, seg, ref, a))
        t = time.time()
        out, steps, size = zpaqlvm.run_config(cfg, seg, [0, 0, a & 255, a >> 8])
        ok = out == ref
        print('%s: %s, %d bytes, %d instructions, %.0f s'
              % (os.path.basename(f), 'back byte for byte' if ok else 'DIFFERENT', len(out), steps, time.time() - t))
        if not ok:
            fails += 1
    if loaded:
        (f1, s1, r1, a1), (f2, s2, r2, a2) = loaded[0], loaded[min(1, len(loaded) - 1)]
        ph, pm = max(a1 & 255, a2 & 255), max(a1 >> 8, a2 >> 8)
        outs, steps, size = zpaqlvm.run_segments(cfg, [s1, s2], [0, 0, ph, pm])
        ok = outs == [r1, r2]
        print('%s and %s in one block: %s' % (os.path.basename(f1), os.path.basename(f2),
                                              'both back' if ok else 'DIFFERENT'))
        if not ok:
            fails += 1
    if fails:
        print('FAIL: %d' % fails)
        sys.exit(1)
    print('poa1 ZPAQL decoder: every segment back byte for byte')


if __name__ == '__main__':
    main()
