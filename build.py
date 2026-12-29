#!/usr/bin/env python3
"""把外掛打包成 .rbz，放在 dist/。用法：python3 build.py"""
import re
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
# 根目錄唯一的 .rb 是註冊檔，同名資料夾是程式；改名後不用改這支
main, = ROOT.glob('*.rb')
folder = ROOT / main.stem
version = re.search(r"VERSION = '([^']+)'", main.read_text('utf-8'))[1]
name = 'modraup_claude_panel' if main.stem == 'modraup_script_runner' else main.stem
out = ROOT / 'dist' / f"{name}_v{version.replace('.', '_')}.rbz"
out.parent.mkdir(exist_ok=True)
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    z.write(main, main.name)
    for f in sorted(folder.rglob('*')):
        if f.is_file() and not f.name.startswith('.'):
            z.write(f, f.relative_to(ROOT).as_posix())
    z.write(ROOT / 'LICENSE', f'{folder.name}/LICENSE')
print(out)
