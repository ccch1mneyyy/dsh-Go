#!/usr/bin/env python3
"""Expose verified whole 0.3 storage modules and unchanged bridge files to tests.

No source extraction, engine emulation, dependency installation, or downloads.
The small fixture forwards package exports to a separately prepared prefix.
"""
import argparse
import hashlib
import json
import shutil
from pathlib import Path


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--prefix', required=True, type=Path)
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    prefix, out = args.prefix.resolve(), args.out.resolve()
    runtime = Path(__file__).resolve().parents[2]
    pins = json.loads((runtime / 'patches/pins.json').read_text())
    sources = {
        '@deepseek-ai/dsh-storage/lib/index.js': '1289574c24ecfa5b134e2750d578c00ae59654de7d00133e117c4cc34095f3a3',
        '@deepseek-ai/dsh-atomic-write/lib/index.js': '2c8c540cafa3ba1b19c05d88aee18b334658608cbafb2bb4a502e9d4d47349a3',
        '@deepseek-ai/cordis/lib/index.js': '29cb37b11d6eda370d8feae82f45a13c2f0b2f886a084e8da67984cb81f55212',
    }
    for name in ['dsh-storage-domain', 'dsh-storage-json']:
        key = f'node_modules/@deepseek-ai/{name}/lib/index.js'
        sources[key.removeprefix('node_modules/')] = pins['patches'][f'companion/{name}.diff']['0.3.0-alpha.1'][key]['after']
        assert json.loads((prefix / f'node_modules/@deepseek-ai/{name}/package.json').read_text())['version'] == '0.3.0-alpha.1'
    for path, expected in sources.items():
        assert sha(prefix / 'node_modules' / path) == expected, path
    dependencies = {'zod': '4.6.6', '@js-temporal/polyfill': '0.5.1', 'jsbi': '4.3.2'}
    for name, version in dependencies.items():
        assert json.loads((prefix / 'node_modules' / name / 'package.json').read_text())['version'] == version, name
    out.mkdir(parents=True, exist_ok=False)
    (out / 'package.json').write_text('{"type":"module"}\n')
    for name in ['dsh-storage', 'dsh-storage-domain', 'dsh-storage-json', 'dsh-atomic-write']:
        package = out / 'node_modules/@deepseek-ai' / name
        package.mkdir(parents=True)
        (package / 'package.json').write_text(json.dumps({'type': 'module', 'main': 'index.js'}) + '\n')
        source = prefix / 'node_modules/@deepseek-ai' / name / 'lib/index.js'
        (package / 'index.js').write_text('export * from ' + json.dumps(source.as_uri()) + ';\n')
    for name in dependencies:
        destination = out / 'node_modules' / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.symlink_to(prefix / 'node_modules' / name, target_is_directory=True)
    bridge = runtime / 'bridge/dsh-go-bridge/lib/companion'
    (out / 'companion').mkdir()
    bridge_hashes = {}
    for name in ['task-store.js', 'task-schema.js', 'schema.js', 'state.js']:
        shutil.copyfile(bridge / name, out / 'companion' / name)
        bridge_hashes[name] = sha(bridge / name)
    evidence = {'scope': 'whole real 0.3 storage modules; unchanged bridge; no source extraction',
                'prefix': str(prefix), 'sources': sources, 'dependencies': dependencies, 'bridge': bridge_hashes}
    (out / 'source-evidence.json').write_text(json.dumps(evidence, indent=2) + '\n')
    print(out)


if __name__ == '__main__':
    main()
