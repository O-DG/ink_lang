"""Runs the comparison benchmarks: the same algorithm in Ink (native, WebAssembly,
JavaScript back ends), C, Java, JavaScript (Node) and Python. Prints a Markdown
table of median run times, compile times, output sizes and source lines.

    ZIG=/path/to/zig WASMTIME=/path/to/wasmtime python docs/comparison/bench/bench.py
"""
import os
import statistics
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..', '..'))
INK = os.path.join(ROOT, 'build', 'ink.exe' if os.name == 'nt' else 'ink')
ZIG = os.environ['ZIG']
WASMTIME = os.environ.get('WASMTIME')
OUT = tempfile.mkdtemp(prefix='ink-bench-')
RUNS = int(os.environ.get('RUNS', '3'))
PROGRAMS = ['fib', 'sieve', 'words', 'mandel']
JAVA_NAME = {'fib': 'Fib', 'sieve': 'Sieve', 'words': 'Words', 'mandel': 'Mandel'}
EXE = '.exe' if os.name == 'nt' else ''


def sh(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True, cwd=HERE)
    if r.returncode != 0:
        raise SystemExit(f'failed: {cmd}\n{r.stdout}\n{r.stderr}')
    return r.stdout.strip()


def timed(cmd):
    t0 = time.perf_counter()
    out = sh(cmd)
    return time.perf_counter() - t0, out


def lines(path):
    with open(path, encoding='utf-8') as f:
        return sum(1 for l in f if l.strip() and not l.strip().startswith(('//', '#', '/*')))


def build(prog):
    """returns {variant: (run command, compile seconds, artifact path, source path)}"""
    v = {}
    src = os.path.join(HERE, prog + '.ink')
    c_out = os.path.join(OUT, prog + '_ink.c')
    exe = os.path.join(OUT, prog + '_ink' + EXE)
    t0 = time.perf_counter()
    sh([INK, 'build', src, '-o', c_out])
    t1 = time.perf_counter()
    sh([ZIG, 'cc', '-O2', '-ffp-contract=off', c_out, '-o', exe])
    t2 = time.perf_counter()
    v['Ink (native)'] = ([exe], (t1 - t0, t2 - t1), exe, src)
    if WASMTIME:
        wasm = os.path.join(OUT, prog + '.wasm')
        t0 = time.perf_counter()
        sh([INK, 'build', src, '--target=wasm', '-o', wasm])
        v['Ink (wasm)'] = ([WASMTIME, 'run', '-W', 'gc=y', '-W', 'function-references=y', wasm], (time.perf_counter() - t0, 0), wasm, src)
    mjs = os.path.join(HERE, '_' + prog + '.mjs')
    t0 = time.perf_counter()
    sh([INK, 'build', src, '--target=js', '-o', mjs])
    v['Ink (JS)'] = (['node', os.path.join(HERE, 'run_ink_js.mjs'), './_' + prog + '.mjs'], (time.perf_counter() - t0, 0), mjs, src)
    cexe = os.path.join(OUT, prog + '_c' + EXE)
    t0 = time.perf_counter()
    sh([ZIG, 'cc', '-O2', '-ffp-contract=off', os.path.join(HERE, prog + '.c'), '-o', cexe])
    v['C'] = ([cexe], (0, time.perf_counter() - t0), cexe, os.path.join(HERE, prog + '.c'))
    jname = JAVA_NAME[prog]
    t0 = time.perf_counter()
    sh(['javac', '-d', OUT, os.path.join(HERE, jname + '.java')])
    v['Java'] = (['java', '-cp', OUT, jname], (time.perf_counter() - t0, 0), os.path.join(OUT, jname + '.class'), os.path.join(HERE, jname + '.java'))
    v['JavaScript (Node)'] = (['node', os.path.join(HERE, prog + '.js')], (0, 0), os.path.join(HERE, prog + '.js'), os.path.join(HERE, prog + '.js'))
    v['Python'] = ([sys.executable, os.path.join(HERE, prog + '.py')], (0, 0), os.path.join(HERE, prog + '.py'), os.path.join(HERE, prog + '.py'))
    return v


def main():
    results = {}
    for prog in PROGRAMS:
        variants = build(prog)
        expected = None
        for name, (cmd, compile_s, art, src) in variants.items():
            times = []
            out = ''
            for _ in range(RUNS):
                t, out = timed(cmd)
                times.append(t)
            norm = ' '.join(out.split())
            if expected is None:
                expected = norm
            elif norm != expected:
                raise SystemExit(f'{prog}: {name} printed {norm!r}, expected {expected!r}')
            results[(prog, name)] = (statistics.median(times), compile_s, os.path.getsize(art), lines(src))
        print(f'{prog}: all variants print {expected}', file=sys.stderr)
    names = list(build('fib').keys())
    print('| 언어 | ' + ' | '.join(PROGRAMS) + ' |')
    print('|---|' + '---:|' * len(PROGRAMS))
    for name in names:
        cells = []
        for prog in PROGRAMS:
            t = results[(prog, name)][0]
            c = results[(prog, 'C')][0]
            cells.append(f'{t:.2f}s ({t / c:.1f}×)')
        print(f'| {name} | ' + ' | '.join(cells) + ' |')
    print()
    print('| 언어 | 컴파일(번역+C) | 결과물 크기 | 소스 줄 수 (fib/sieve/words/mandel) |')
    print('|---|---:|---:|---|')
    for name in names:
        comp = results[('sieve', name)][1]
        size = results[('sieve', name)][2]
        ls = '/'.join(str(results[(p, name)][3]) for p in PROGRAMS)
        print(f'| {name} | {comp[0]:.2f}s + {comp[1]:.2f}s | {size / 1024:.0f} KB | {ls} |')
    for prog in PROGRAMS:
        try:
            os.remove(os.path.join(HERE, '_' + prog + '.mjs'))
        except OSError:
            pass


main()
