#!/usr/bin/env python3
"""Generate provider discovery package diffs from the untouched 0.3 release."""
import argparse
import difflib
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
DSH_VERSION = '0.3.0-alpha.1'
UPSTREAM_COMMIT = '741a7ae1a55f760398cf93ae3fd9dbd97cb07e90'
FILES = {
    'llm-index.js': 'dsh-llm/lib/index.js',
    'llm-types-index.js': 'dsh-llm/lib/types/index.js',
    'llm-index.d.ts': 'dsh-llm/lib/types/index.d.ts',
    'types.d.ts': 'dsh-llm/lib/types/types.d.ts',
    'typert.host.js': 'dsh-llm/lib/typert.host.js',
    'typert.remote-client.js': 'dsh-llm/lib/typert.remote-client.js',
    'typert.remote-client.d.ts': 'dsh-llm/lib/typert.remote-client.d.ts',
    'piai-index.js': 'dsh-llm-pi-ai/lib/index.js',
    'llm-types-index.js.map': 'dsh-llm/lib/types/index.js.map',
    'llm-index.d.ts.map': 'dsh-llm/lib/types/index.d.ts.map',
    'llm-types-types.js': 'dsh-llm/lib/types/types.js',
    'llm-types-types.js.map': 'dsh-llm/lib/types/types.js.map',
    'types.d.ts.map': 'dsh-llm/lib/types/types.d.ts.map',
    'typert.remote-client.d.ts.map': 'dsh-llm/lib/typert.remote-client.d.ts.map',
    'llm-source-index.ts': 'dsh-llm/src/index.ts',
    'llm-source-types.ts': 'dsh-llm/src/types.ts',
    'piai-discovery.js.map': 'dsh-llm-pi-ai/lib/types/discovery.js.map',
    'piai-discovery.d.ts': 'dsh-llm-pi-ai/lib/types/discovery.d.ts',
    'piai-discovery.d.ts.map': 'dsh-llm-pi-ai/lib/types/discovery.d.ts.map',
    'piai-source-discovery.ts': 'dsh-llm-pi-ai/src/discovery.ts',
    'remotes-client.js': 'dsh-api-remotes/lib/client.js',
    'remotes-client.js.map': 'dsh-api-remotes/lib/client.js.map',
}
PURPOSES = {
    'dsh-llm': (
        '0.3 has no per-request discovery headers or header-aware Remote capability.',
        'Keep typed Host/remote codecs and the separate capability; older Hosts must refuse explicit headers.',
        'Regenerate with official Typert; verify provider-discovery-headers.test.mjs.',
    ),
    'dsh-llm-pi-ai': (
        '0.3 discovery reads only stored profile headers; explicit draft headers still need an override.',
        'Omission inherits, an empty list clears, and a supplied list replaces for this request only.',
        'Keep credential, protocol and attribution precedence; verify provider-discovery-headers.test.mjs.',
    ),
    'dsh-api-remotes': (
        'The browser Remote assembly embeds the generated LLM codecs and capability.',
        'Rebuild through the official client preset; verify provider-discovery-headers.test.mjs.',
    ),
}


def publish_patch(path, text):
    pending = path.with_name(path.name + '.tmp')
    pending.write_text(text, encoding='utf-8', newline='\n')
    pending.replace(path)


def validate_output(output, *inputs):
    output = output.resolve()
    for source in inputs:
        source = source.resolve()
        if output == source or output.is_relative_to(source):
            raise ValueError('output must be outside each read-only input: ' + str(source))
    return output


def package_artifacts(prefix, build):
    """Check every real preimage before preparing any publishable artifact."""
    prefix, build = prefix.resolve(), build.resolve()
    patches = {}
    pins = {'schema': 2, 'patches': {}, 'targetSets': {}}
    packages = {Path(relative).parts[0] for relative in FILES.values()}
    for package in sorted(packages):
        manifest = prefix / 'node_modules/@deepseek-ai' / package / 'package.json'
        if json.loads(manifest.read_text(encoding='utf-8'))['version'] != DSH_VERSION:
            raise ValueError('expected untouched ' + DSH_VERSION + ' package: ' + package)
    for output, package_path in FILES.items():
        relative = 'node_modules/@deepseek-ai/' + package_path
        before = (prefix / relative).read_bytes()
        pristine = (build / 'pristine' / output).read_bytes()
        after = (build / 'candidate' / output).read_bytes()
        if pristine != before:
            raise ValueError(relative + ': pristine source build differs from the installed release')
        if after == before:
            continue
        package = Path(package_path).parts[0]
        name = package + '.diff'
        if name not in patches:
            patches[name] = ''.join('# Provider discovery: ' + text + '\n' for text in PURPOSES[package])
            patches[name] += '# Source: deepseek-harness ' + UPSTREAM_COMMIT + '\n'
            pins['patches'][name] = {DSH_VERSION: {}}
        chunks = difflib.unified_diff(
            before.decode('utf-8').splitlines(True), after.decode('utf-8').splitlines(True),
            'a/' + relative, 'b/' + relative)
        # Published source maps have no final LF. Keep their exact bytes and
        # express this through the standard marker, without joining two lines.
        patches[name] += ''.join(line if line.endswith('\n') else
                                line + '\n\\ No newline at end of file\n' for line in chunks)
        pins['patches'][name][DSH_VERSION][relative] = {
            'before': hashlib.sha256(before).hexdigest(),
            'after': hashlib.sha256(after).hexdigest(),
        }
    if not patches:
        raise ValueError('source patch produced no provider discovery changes')
    names = sorted(patches)
    pins['targetSets'] = {target: names for target in ['android', 'ohos']}
    return patches, pins


def publish_artifacts(prefix, build, output):
    output = validate_output(output, prefix, build, HERE.parent.parent)
    patches, pins = package_artifacts(prefix, build)
    output.mkdir(parents=True, exist_ok=True)
    for name in sorted(patches):
        publish_patch(output / name, patches[name])
    # Publish the manifest last. A failed generation is not a usable patch set.
    publish_patch(output / 'pins.json', json.dumps(pins, indent=2, sort_keys=True) + '\n')
    return sorted(patches)


def generate(source, prefix, tools, output, node='node'):
    source, prefix, tools = (path.resolve() for path in (source, prefix, tools))
    output = validate_output(output, source, prefix, tools, HERE.parent.parent)
    with tempfile.TemporaryDirectory(prefix='dsh-provider-headers-') as directory:
        build = Path(directory) / 'build'
        subprocess.run([node, str(HERE / 'build.mjs'), str(source), str(prefix),
                        str(tools), str(build)], check=True)
        return publish_artifacts(prefix, build, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True,
                        help='official upstream Git repository (bare accepted) at ' + UPSTREAM_COMMIT + '; read only')
    parser.add_argument('--prefix', type=Path, required=True,
                        help='untouched ' + DSH_VERSION + ' npm prefix, without downstream patches')
    parser.add_argument('--tools', type=Path, required=True,
                        help='npm prefix with the official locked build dependencies')
    parser.add_argument('--output', type=Path, required=True,
                        help='isolated artifact directory, outside inputs and this repository')
    parser.add_argument('--node', default='node')
    args = parser.parse_args()
    names = generate(args.source, args.prefix, args.tools, args.output, args.node)
    print('Generated', len(names), 'package diffs and partial pins in', args.output)


if __name__ == '__main__':
    main()
