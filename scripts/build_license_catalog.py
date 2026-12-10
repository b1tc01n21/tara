"""Index Flutter's bundled notices so Umbrel can serve one package at a time."""
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import sys


def build(assets):
    directory = assets / 'license-catalog'
    directory.mkdir(exist_ok=True)
    by_package = defaultdict(list)
    # This is the NOTICES format consumed by Flutter ServicesBinding.
    for entry in (assets / 'NOTICES').read_bytes().decode('utf-8').split('\n' + '-' * 80 + '\n'):
        names, separator, terms = entry.partition('\n\n')
        if not separator:
            if entry.strip():
                raise ValueError('Unrecognized Flutter NOTICES entry')
            continue
        for name in names.split('\n'):
            by_package[name].append(terms)
    if not by_package:
        raise ValueError('Empty Flutter license catalog')
    index = {}
    for name, entries in by_package.items():
        data = json.dumps(entries, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
        filename = hashlib.sha256(data).hexdigest() + '.json'
        (directory / filename).write_bytes(data)
        index[name] = [filename, len(entries)]
    (directory / 'index.json').write_text(json.dumps(index, separators=(',', ':')), encoding='utf-8')


if __name__ == '__main__':
    build(Path(sys.argv[1]))
