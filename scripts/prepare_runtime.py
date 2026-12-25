"""Make a staged uv Python relocatable without shipping the builder's paths."""
import os
from pathlib import Path
import shutil
import subprocess
import sys


def prepare(core):
    for cache in core.rglob('__pycache__'):
        if not cache.is_symlink():
            shutil.rmtree(cache)
    for path in core.rglob('*.pyc'):
        path.unlink()
    library = core / 'lib/libpython3.11.dylib'
    original = subprocess.check_output(['otool', '-D', library], text=True).splitlines()[1]
    if original.startswith('/'):
        prefix = str(Path(original).parent.parent)
        config = core / 'lib/python3.11/_sysconfigdata__darwin_darwin.py'
        text = config.read_text()
        if prefix in text:
            text = text.replace(prefix, '{python_prefix}')
            text += """
import sys
for key, value in build_time_vars.items():
    if isinstance(value, str):
        build_time_vars[key] = value.replace('{python_prefix}', sys.base_prefix)
"""
            config.write_text(text)
        subprocess.run(['install_name_tool', '-id', '@rpath/' + library.name, library], check=True)
        subprocess.run(['codesign', '--force', '--sign', '-', library], check=True)


def verify(app):
    private = [os.fsencode(Path.home()) + b'/', os.fsencode(Path.cwd()) + b'/']
    for path in app.rglob('*'):
        if path.is_symlink():
            data = os.fsencode(os.readlink(path))
        elif path.is_file():
            data = path.read_bytes()
        else:
            continue
        if any(marker in data for marker in private) or path.suffix in {'.pyc', '.wav'}:
            raise SystemExit(f'Unexpected local path or asset in {path.relative_to(app)}')


if __name__ == '__main__':
    action, destination = sys.argv[1:]
    {'prepare': prepare, 'verify': verify}[action](Path(destination))
