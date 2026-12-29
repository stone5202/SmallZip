# 產生測試用壓縮檔（直接寫 ZIP 位元組，才能控制檔名編碼）。用法：python3 -I make_fixtures.py <資料夾>
import io, struct, sys, tarfile, zipfile, zlib
out = sys.argv[1]

def raw_zip(name, items, flag=0):
    body = directory = b''
    for path, data in items:
        crc, folder = zlib.crc32(data), path.endswith(b'/')
        offset = len(body)
        body += struct.pack('<IHHHHHIIIHH', 0x04034b50, 20, flag, 0, 0x6000, 0x5b9d, crc, len(data), len(data), len(path), 0) + path + data
        directory += struct.pack('<IHHHHHHIIIHHHHHII', 0x02014b50, 20, 20, flag, 0, 0x6000, 0x5b9d, crc, len(data), len(data), len(path), 0, 0, 0, 0, 0x10 if folder else 0x20, offset) + path
    end = struct.pack('<IHHHHIIH', 0x06054b50, 0, 0, len(items), len(items), len(directory), len(body), 0)
    open(f'{out}/{name}', 'wb').write(body + directory + end)

def named(name, paths, encoding, flag=0):
    raw_zip(name, [(p.encode(encoding), b'' if p.endswith('/') else p.encode()) for p in paths], flag)

tw = ['測試資料/', '測試資料/報告許功蓋.txt', '測試資料/影像檢查.csv', '測試資料/子層/閱讀說明.txt']
named('big5.zip', tw, 'cp950')
named('gbk.zip', ['测试资料/', '测试资料/报告说明.txt', '测试资料/图像检查.csv'], 'gbk')
named('sjis.zip', ['テスト/', 'テスト/ソフト一覧表.txt', 'テスト/カタカナ.txt'], 'cp932')
named('utf8.zip', tw, 'utf-8', 0x800)
named('mac.zip', tw, 'utf-8')
raw_zip('evil.zip', [(b'../../evil1.txt', b'x'), (b'/tmp/evil2.txt', b'x'), (b'ok.txt', b'ok'), (b'a/../../evil3.txt', b'x')])
raw_zip('dup.zip', [(b'a.txt', b'1'), (b'A.txt', b'2'), (b'a.txt', b'3')])
raw_zip('junk.zip', [(b'doc/a.txt', b'1'), (b'doc/.DS_Store', b'2'), (b'__MACOSX/doc/._a.txt', b'3'), (b'doc/.env', b'4')])
raw_zip('one.zip', [(b'only.txt', b'1')])

def link(name, target):
    info = zipfile.ZipInfo(name); info.create_system = 3; info.external_attr = 0o120777 << 16
    return info, target
with zipfile.ZipFile(f'{out}/links.zip', 'w') as z:
    z.writestr(*link('dir/good', '../ok.txt')); z.writestr(*link('dir/bad', 'x/../../../../secret'))
    z.writestr(*link('up', '../../outside')); z.writestr('ok.txt', 'ok'); z.writestr('dir/f.txt', 'f')
with tarfile.open(f'{out}/abs.tar', 'w') as t:
    i = tarfile.TarInfo('abs'); i.type = tarfile.SYMTYPE; i.linkname = '/etc/hosts'; t.addfile(i)
    i = tarfile.TarInfo('r.txt'); i.size = 2; t.addfile(i, io.BytesIO(b'ok'))
    i = tarfile.TarInfo('ro'); i.type = tarfile.DIRTYPE; i.mode = 0o555; t.addfile(i)
    i = tarfile.TarInfo('ro/f.txt'); i.size = 2; i.mode = 0o444; t.addfile(i, io.BytesIO(b'ok'))
for ext in ('gz', 'bz2', 'xz'):
    with tarfile.open(f'{out}/包.tar.{ext}', f'w:{ext}') as t:
        for n in ('夾/內容.txt', '夾/b.txt'):
            i = tarfile.TarInfo(n); i.size = 2; t.addfile(i, io.BytesIO(b'ok'))
named('short.zip', ['报告.txt'], 'gbk')
