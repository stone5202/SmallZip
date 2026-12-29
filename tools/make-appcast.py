#!/usr/bin/env python3
"""產生已簽名的更新清單 build/appcast.xml，和 SmallZip.dmg 一起放上 GitHub Release。
先執行 ./build.sh --release 和 tools/make-dmg.sh。私鑰從鑰匙圈讀，不會寫進檔案。
用法：python3 -I tools/make-appcast.py [--dmg 檔案] [--plist 檔案] [--url 下載網址] [--out 檔案]（後面幾項只有測試時才用）"""
import argparse, email.utils, os, plistlib, re, subprocess, sys
from xml.sax.saxutils import escape, quoteattr
os.chdir(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
a = argparse.ArgumentParser(); a.add_argument('--dmg', default='build/SmallZip.dmg'); a.add_argument('--plist', default='Info.plist'); a.add_argument('--url'); a.add_argument('--out', default='build/appcast.xml'); a = a.parse_args()
SIGN = ['Vendor/Sparkle/bin/sign_update', '--account', 'net.yuchenhome.smallzip']
info = plistlib.load(open(a.plist, 'rb')); version, build = info['CFBundleShortVersionString'], info['CFBundleVersion']

def notes(path):
    """更新紀錄裡這一版的條列，去掉 Markdown 記號。"""
    text = open(path, encoding='utf-8').read()
    found = re.search(r'^## ' + re.escape(version) + r'\b.*?\n(.*?)(?=^## |\Z)', text, re.S | re.M)
    if not found: sys.exit(f'{path} 沒有 {version} 的更新紀錄')
    return re.sub(r'\[([^]]+)\]\([^)]*\)', r'\1', re.sub(r'[*`]|^#+ ', '', re.sub(r'^- ', '• ', found[1].strip(), flags=re.M), flags=re.M))

signature = subprocess.run(SIGN + ['-p', a.dmg], check=True, capture_output=True, text=True).stdout.strip()
subprocess.run(SIGN + ['--verify', a.dmg, signature], check=True, capture_output=True)
url = a.url or f'https://github.com/stone5202/SmallZip/releases/download/v{version}/SmallZip.dmg'
open(a.out, 'w', encoding='utf-8').write(f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>SmallZip</title>
    <item>
      <title>{version}</title>
      <pubDate>{email.utils.formatdate()}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:bundleIdentifier>{info['CFBundleIdentifier']}</sparkle:bundleIdentifier>
      <sparkle:minimumSystemVersion>{info['LSMinimumSystemVersion']}</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description xml:lang="en" sparkle:format="plain-text">{escape(notes('CHANGELOG.en.md'))}</description>
      <description xml:lang="zh-Hant" sparkle:format="plain-text">{escape(notes('CHANGELOG.md'))}</description>
      <enclosure url={quoteattr(url)} length="{os.path.getsize(a.dmg)}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>
''')
subprocess.run(SIGN + [a.out], check=True, capture_output=True)
subprocess.run(SIGN + ['--verify', a.out], check=True, capture_output=True)
print(f'{a.out}：{version}（{build}），下載網址 {url}')
