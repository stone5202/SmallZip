# 小壓縮

<p align="center">
  <strong>繁體中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/screenshots/icon.png" width="128" alt="小壓縮的圖示">
</p>

小壓縮（SmallZip）是 macOS 的壓縮與解壓縮工具。按兩下就解開，按右鍵就壓縮；Windows 傳來的中文檔名不亂碼，傳給 Windows 的也不亂碼。

> 目前版本：0.9.1（測試版） · 介面語言：繁體中文、English（跟隨系統）

更新內容請看[更新紀錄](CHANGELOG.md)。

## 畫面

<p align="center">
  <img src="docs/screenshots/archive.zh-Hant.png" width="80%" alt="壓縮檔視窗：檔案清單、搜尋與預覽">
</p>
<p align="center">
  <img src="docs/screenshots/compress.zh-Hant.png" width="80%" alt="建立壓縮檔視窗：一般分享、給 Windows、盡可能小三張卡片">
</p>

## 下載與使用

1. 到 [Releases](https://github.com/stone5202/SmallZip/releases/latest) 下載 `SmallZip.dmg`，打開後把小壓縮拉到「應用程式」，再退出 SmallZip 磁碟。
2. App 沒有經過 Apple 公證，第一次打開時 macOS 會擋下來。到「系統設定 → 隱私權與安全性」，在最下方按「仍要打開」。
3. 照首次畫面把小壓縮設為預設程式，並打開 Finder 右鍵選單。

需要 macOS 14 以上和 Apple 晶片。

## 功能

**解壓縮**
- 打開 ZIP、ZIPX、7z、RAR、TAR、GZ、BZ2、XZ、ZST、LZMA、Z、LZH、CAB、CPIO、WIM、ISO，以及分卷（`.001`）。也能查看 JAR、CBZ、CBR、EPUB 的內容。
- 按兩下直接解開；按住 Option 按兩下，先看內容。
- 自動判斷舊式中文檔名的編碼，沒有把握時列出不同讀法讓你選。
- 一次解好幾個加密的壓縮檔時，密碼只要輸入一次。
- 所在位置不能寫入時，可以改存到桌面或其他位置。
- 只解開選取的項目、直接拖到 Finder、搜尋檔名、按空白鍵預覽。
- 檢查壓縮檔有沒有損壞。
- 解開後的壓縮檔可以保留、每次詢問或丟到垃圾桶。

**壓縮**
- 建立 ZIP、7z、TAR、TAR.GZ、TAR.BZ2、TAR.XZ。
- 三張卡片：一般分享、給 Windows、盡可能小。也能把自己的設定存成卡片。
- 「給 Windows」會用 Big5 檔名，並處理 Windows 不允許的檔名和 Mac 專用的隱藏檔。
- 密碼（AES-256）、分卷、排除不要的檔案、每個項目各壓一個。

**Finder 右鍵**
- 選單第一層就有解壓縮、壓縮成 ZIP、壓縮給 Windows。

## 安全與隱私

- 不覆蓋現有的檔案，同名時自動編號。
- 先解到暫存位置，完成後才放到目的地；中途取消或失敗不會留下半套檔案。
- 擋下會把檔案寫到目的地外面的壓縮檔。
- 網路下載的標記會保留到解開的檔案上，macOS 的安全檢查照常進行。
- 沒有帳號、廣告或使用統計。「檢查新版本」預設關閉，打開後只向 GitHub 讀取版本號碼。

## 已知限制

- 不能建立 RAR（RAR 的授權不允許）。
- 不能修改現有的壓縮檔，請解開後重新壓縮。
- ZIP 的密碼只能用英文、數字和符號；7z 沒有這個限制。
- 分卷的 ZIP 使用 UTF-8 檔名，很舊的 Windows 程式可能顯示亂碼。

## 自己建置

需要 Xcode，不需要其他套件。

```sh
./build.sh              # 產生 build/SmallZip.app
./build.sh --release    # 產生 build/SmallZip.zip
tools/make-dmg.sh       # 再做成 build/SmallZip.dmg
Tests/run.sh            # 解壓縮測試
Tests/run-compress.sh   # 壓縮測試
Tests/run-ui.sh         # 介面測試
```

## 授權

小壓縮以 [MIT 授權](LICENSE)釋出。壓縮引擎是 [7-Zip](https://www.7-zip.org) 26.06，版權屬於 Igor Pavlov，以 GNU LGPL 授權，其中 RAR 解壓縮部分另有 unRAR 限制。全文在 [Vendor/7zip/License.txt](Vendor/7zip/License.txt)，原始碼在 [7-zip.org](https://www.7-zip.org/download.html)。
