#!/usr/bin/env python3
"""Create a local source archive and a concrete Homebrew formula. Publishes nothing."""
import argparse
import hashlib
from pathlib import Path
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('output', type=Path)
arguments = parser.parse_args()
root = Path(__file__).resolve().parents[2]
output = arguments.output.expanduser().resolve()
output.mkdir(parents=True, exist_ok=True)
archive = output / 'amcp-0.1.0-local.tar.gz'
with archive.open('wb') as destination:
    subprocess.run(['git', 'archive', '--format=tar.gz', '--prefix=amcp/', 'HEAD'], cwd=root, stdout=destination, check=True)
checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
formula = output / 'Formula' / 'amcp-local.rb'
formula.parent.mkdir(exist_ok=True)
template = (Path(__file__).parent / 'amcp-local.rb.in').read_text()
formula.write_text(template.replace('@@SOURCE_URL@@', archive.as_uri()).replace('@@SHA256@@', checksum))
assert '@@' not in formula.read_text()
assert hashlib.sha256(archive.read_bytes()).hexdigest() == checksum
print(f'Source: {archive}')
print(f'Formula: {formula}')
print(f'SHA256: {checksum}')
