# SmallZip

<p align="center">
  <a href="README.md">繁體中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="docs/screenshots/icon.png" width="128" alt="SmallZip icon">
</p>

SmallZip is a small archive tool for macOS. Double-click to extract, right-click to compress. Chinese file names stay readable, both from Windows and to Windows.

> Current version: 0.9.1 (beta) · Languages: Traditional Chinese, English (follows the system)

See the [changelog](CHANGELOG.en.md) for what's new.

## Screenshots

<p align="center">
  <img src="docs/screenshots/archive.en.png" width="80%" alt="Archive window with file list, search and preview">
</p>
<p align="center">
  <img src="docs/screenshots/compress.en.png" width="80%" alt="Create Archive window with the Everyday, For Windows and Smallest cards">
</p>

## Download

1. Get `SmallZip.dmg` from [Releases](https://github.com/stone5202/SmallZip/releases/latest), open it, drag SmallZip to Applications, then eject the SmallZip disk.
2. The app is not notarized by Apple, so macOS blocks it the first time. Go to System Settings → Privacy & Security and click Open Anyway at the bottom.
3. Follow the welcome screen to make SmallZip the default app and turn on the Finder menu.

Requires macOS 14 or later on Apple silicon.

## Features

**Extract**
- Opens ZIP, ZIPX, 7z, RAR, TAR, GZ, BZ2, XZ, ZST, LZMA, Z, LZH, CAB, CPIO, WIM, ISO and split archives (`.001`). It can also look inside JAR, CBZ, CBR and EPUB files.
- Double-click to extract. Hold Option while double-clicking to look inside first.
- Detects the encoding of older Chinese file names, and shows the possible readings when it isn’t sure.
- Enter a password once for several encrypted archives.
- If the location can’t be written to, save to the desktop or somewhere else instead.
- Extract only what you select, drag files to Finder, search by name, and press Space to preview.
- Test an archive for damage.
- Keep the archive afterwards, be asked each time, or move it to the Trash.

**Compress**
- Creates ZIP, 7z, TAR, TAR.GZ, TAR.BZ2 and TAR.XZ.
- Three cards: Everyday, For Windows and Smallest. Save your own settings as a card too.
- For Windows uses Big5 names, fixes names Windows doesn't allow and leaves out hidden Mac files.
- Passwords (AES-256), split archives, exclusions, and one archive per item.

**Finder menu**
- Extract, Compress to ZIP and Compress for Windows sit in the main right-click menu.

## Safety and privacy

- Never overwrites your files. Items with the same name get a number.
- Extracts to a temporary place first, so a cancelled or failed job leaves nothing half done.
- Blocks archives that try to write outside the destination.
- Keeps the download mark on extracted files, so macOS security checks still apply.
- No accounts, ads or usage statistics. Checking for updates is off by default and only reads the version number from GitHub.

## Known limits

- Can't create RAR archives. The RAR licence doesn't allow it.
- Can't change an existing archive. Extract it and compress again.
- ZIP passwords can only use English letters, digits and symbols. 7z has no such limit.
- Split ZIP archives use UTF-8 names, which very old Windows apps may show incorrectly.

## Build it yourself

You need Xcode and nothing else.

```sh
./build.sh              # creates build/SmallZip.app
./build.sh --release    # creates build/SmallZip.zip
tools/make-dmg.sh       # then creates build/SmallZip.dmg
Tests/run.sh            # extraction tests
Tests/run-compress.sh   # compression tests
Tests/run-ui.sh         # interface tests
```

## Licence

SmallZip is released under the [MIT licence](LICENSE). The archive engine is [7-Zip](https://www.7-zip.org) 26.06, copyright Igor Pavlov, under the GNU LGPL, with the unRAR restriction on its RAR code. The full text is in [Vendor/7zip/License.txt](Vendor/7zip/License.txt) and the source is at [7-zip.org](https://www.7-zip.org/download.html).
