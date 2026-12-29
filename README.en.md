# SmallZip

<p align="center">
  <a href="README.md">繁體中文</a> · <strong>English</strong>
</p>

<p align="center">
  <img src="docs/screenshots/icon.png" width="128" alt="SmallZip icon">
</p>

SmallZip is a small archive tool for macOS. Double-click to extract, right-click to compress. Chinese file names stay readable, both from Windows and to Windows.

> Current version: 0.10.0 (beta) · Languages: Traditional Chinese, English (follows the system)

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
- Passwords can be kept in this Mac's keychain and are tried automatically on encrypted archives.

**Change archives**
- Add, delete and rename items in ZIP, 7z and TAR archives. Undo until you close the window.
- Open a file inside an archive, edit it, and save it back.

**Compress**
- Creates ZIP, 7z, TAR, TAR.GZ, TAR.BZ2 and TAR.XZ.
- Three cards: Everyday, For Windows and Smallest. Save your own settings as a card too.
- For Windows uses Big5 names, fixes names Windows doesn't allow and leaves out hidden Mac files.
- Passwords (AES-256), split archives, exclusions, and one archive per item.

**Finder and macOS**
- Extract, Compress to ZIP and Compress for Windows sit in the main right-click menu. Choose and reorder the items yourself.
- Select an archive and press Space to see what's inside without extracting it.
- File Shelf: collect files in the menu bar, then compress them together (off by default).
- Extract, compress and compress for Windows in the Shortcuts app.
- Your Mac stays awake while a job runs, and longer jobs notify you when they finish.

## Safety and privacy

- Never overwrites your files. Items with the same name get a number.
- Extracts to a temporary place first, so a cancelled or failed job leaves nothing half done.
- Blocks archives that try to write outside the destination.
- Keeps the download mark on extracted files, so macOS security checks still apply.
- Changes to an archive are made on a copy, which replaces the original only after its contents are checked.
- Passwords stay in this Mac's keychain, unlocked with Touch ID or your login password.
- No accounts, ads or usage statistics. Automatic update checks are off by default. A check only reads update information from GitHub; nothing is downloaded until you click Update, and the signature is checked before installing.

## Known limits

- Can't create RAR archives. The RAR licence doesn't allow it.
- Only ZIP, 7z and TAR (and CBZ) archives can be changed directly. For other formats and split archives, extract and compress again.
- The top-level Finder menu doesn't appear in Desktop and Documents folders synced with iCloud. This is a macOS limit; use Services in the right-click menu there.
- ZIP passwords can only use English letters, digits and symbols. 7z has no such limit.
- Split ZIP archives use UTF-8 names, which very old Windows apps may show incorrectly.

## Build it yourself

You need Xcode. 7-Zip and Sparkle are already in the repository.

```sh
./build.sh              # creates build/SmallZip.app
./build.sh --release    # creates build/SmallZip.zip
tools/make-dmg.sh       # then creates build/SmallZip.dmg
Tests/run.sh            # extraction tests
Tests/run-compress.sh   # compression tests
Tests/run-edit.sh       # editing and preview tests
Tests/run-ui.sh         # interface tests
Tests/run-ui.sh safety  # tests that edits are never lost
```

## Licence

SmallZip is released under the [MIT licence](LICENSE). The archive engine is [7-Zip](https://www.7-zip.org) 26.06, copyright Igor Pavlov, under the GNU LGPL, with the unRAR restriction on its RAR code. The full text is in [Vendor/7zip/License.txt](Vendor/7zip/License.txt) and the source is at [7-zip.org](https://www.7-zip.org/download.html).

Updates are handled by [Sparkle](https://sparkle-project.org) 2.11.1, under the MIT licence. The full text is in [Vendor/Sparkle/LICENSE](Vendor/Sparkle/LICENSE).
