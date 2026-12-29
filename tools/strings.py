#!/usr/bin/env python3
"""檢查介面文字：原始碼裡的中文是否都會查表、英文翻譯是否齊全。
用法：strings.py <swiftc 擷取的 .stringsdata 資料夾> [--list]"""
import glob, json, re, sys
keys, places, unplaced = {}, set(), set()
for path in glob.glob(sys.argv[1] + '/*.stringsdata'):
    data = json.load(open(path, encoding='utf-8'))
    source = data['source'].split('/')[-1]
    for item in data['tables'].get('Localizable', []):
        keys.setdefault(item['key'], source)
        # 捷徑動作的參數名稱沒有位置，但鍵有列出來，一樣檢查有沒有翻譯。
        if 'location' in item: places.add((source, item['location']['startingLine']))
        else: unplaced.add(item['key'])
if '--list' in sys.argv:
    print('\n'.join(sorted(k for k in keys if re.search('[一-龥]', k)))); sys.exit()

bad = []
ALLOW = {l.strip() for l in open('tools/strings-allow.txt', encoding='utf-8') if l.strip()}
LITERAL = re.compile(r'"((?:[^"\\]|\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)|\\.)*)"')
catalog = json.load(open('Resources/Localizable.xcstrings', encoding='utf-8'))['strings']
def in_metadata(path, text):
    # 捷徑動作的句子由系統照中繼資料查表，編譯器不會列出來；參數寫成 ${名稱}。
    key = re.sub(r'\\\(\\\.\$(\w+)\)', r'${\1}', text)
    if not path.endswith('/Shortcuts.swift') or key not in catalog: return False
    keys.setdefault(key, 'Shortcuts.swift'); return True
for path in sorted(glob.glob('Sources/*/*.swift')):
    for number, line in enumerate(open(path, encoding='utf-8'), 1):
        code = re.sub(r'^\s*//.*|\s//\s.*', '', line)
        texts = [t for t in LITERAL.findall(code) if re.search('[一-龥]', re.sub(r'\\\(.*?\)', '', t)) and t not in ALLOW and t not in unplaced and not in_metadata(path, t)]
        if texts and (path.split('/')[-1], number) not in places: bad.append(f'{path}:{number}: 不會翻譯：{" | ".join(texts)}')
bad += [f'{keys[k]}: 沒有英文：{k}' for k in keys if re.search('[一-龥]', k) and 'en' not in catalog.get(k, {}).get('localizations', {})]
bad += [f'Localizable.xcstrings: 用不到：{k}' for k in catalog if k not in keys]
print('\n'.join(bad) or f'介面文字 {len(keys)} 句，中英文齊全'); sys.exit(bool(bad))
