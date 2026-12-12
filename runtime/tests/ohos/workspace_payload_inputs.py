"""Record the actual 0.3 scheduler and file-operation inputs used by workspace actors."""
import json
from pathlib import Path
import re


def workspace_payload_inputs(payload, selected):
    directory = Path('node_modules/@deepseek-ai/dsh-tools/lib')
    pipeline = (payload / directory / 'pipeline.js').read_text()
    imports = re.findall(r'^import .* from "(\./[^"\n]+)";$', pipeline, re.M)
    if len(imports) != 1:
        raise ValueError('Expected one actual implementation import in the public tool pipeline')
    specifier = imports[0]
    tools = (payload / directory / 'index.js').read_text()
    if tools.count(json.dumps(specifier)) != 1:
        raise ValueError('ToolRuntime must import the same implementation as its public pipeline')
    implementation = (directory / specifier).as_posix()
    return list(dict.fromkeys([
        *selected, implementation,
        'node_modules/@deepseek-ai/dsh-util-file-operations/lib/index.js',
    ]))
