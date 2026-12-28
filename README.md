# Global Player — iOS & iPadOS (v1.0.0)

Native SwiftUI media player for **iPhone & iPad** (iOS/iPadOS 16+), mirroring Global Player's Android v5.0.0 design, **Plus Jakarta Sans** typography, **14 Studio themes**, **Auto Picture-in-Picture (PiP)**, **strictly scoped search**, **IPTV/Xtream/M3U**, **on-device Video & Audio Compressor**, and **Private Vault**.

> **Developer:** `Developed by Gautam Jangid .`  
> **Telegram:** [@Gautamkumar718](https://t.me/Gautamkumar718)  
> Global Player is a media player only and does not provide any content.

---

## How to Build the Unsigned `.ipa` (for ESign, LiveContainer & SideStore)

This source package was created on an Ubuntu Linux VM without macOS/Xcode/Apple iOS SDK, so it includes a ready-to-run **free GitHub Actions (`macos-15`) workflow** that compiles the real native `arm64` unsigned `.ipa` automatically:

1. Create a new GitHub repository (public or private) and upload/push the contents of this folder (including `.github/workflows/build-unsigned-ipa.yml`).
2. Open the **Actions** tab → select **Build Unsigned iOS IPA** → click **Run workflow** (also runs automatically on push to `main`/`master`).
3. Download the **`GlobalPlayer-iOS-unsigned`** artifact, unzip it to get **`GlobalPlayer-iOS-unsigned.ipa`**, and install/sign it with **ESign**, **LiveContainer**, or **SideStore**.

### Build locally on a Mac with Xcode 16+
```bash
brew install xcodegen
xcodegen generate
open GlobalPlayer.xcodeproj
```
Or build an unsigned `.ipa` from the terminal:
```bash
xcodebuild clean build \
  -project GlobalPlayer.xcodeproj \
  -scheme GlobalPlayer \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY=""
mkdir -p Payload
cp -R build/DerivedData/Build/Products/Release-iphoneos/GlobalPlayer.app Payload/GlobalPlayer.app
zip -qry GlobalPlayer-iOS-unsigned.ipa Payload
```

---

## Features

- **Universal iPhone & iPad UI:** Adaptive `NavigationSplitView` sidebar on iPadOS, frosted floating tab bar + `MiniPlayerBar` on iPhone.
- **14 Studio Themes + 2×2 Mode Cards:** Adaptive, Dark, Light, **AMOLED Black (`#000000`)**, Crimson (default), Gold, Emerald, Velvet, Copper, Mono, Rose, Teal, Indigo, Sky, Cobalt, Mint, Coral, Lavender.
- **Bundled Plus Jakarta Sans** (Regular, Medium, SemiBold, Bold, ExtraBold).
- **Seamless Auto Picture-in-Picture (PiP) & Background Audio:** `AVPictureInPictureController` with `canStartPictureInPictureAutomaticallyFromInline` and dedicated PiP settings.
- **Full Video Player:** Horizontal swipe-to-seek, brightness/volume vertical swipes (swappable), pinch zoom & pan, double-tap seek, long-press 2× speed boost, **pinned SRT/VTT subtitle overlay** (never shifts on zoom/pan), customizable top-bar shortcuts + live **Customise** dialog, `CinemaSeekBar`, Loop (`Off`/`One`/`All`), A–B repeat, Mirror, Night Dim, Screenshot, Sleep Timer, Kids Lock, Quality/Audio/Subtitle pickers.
- **Strictly Scoped Search:** Videos searches only local videos; Music searches only local music; Live TV searches only playlists/VOD; Streams searches only saved streams; More → Global Search searches all with filter chips. Clean search history (no partial prefixes like `"O"`, `"Od"`, `"Ody"`).
- **On-Device Video & Audio Compressor:** Built with `AVAssetExportSession` (`480p`, `720p`, `1080p`, `HEVC 1080p`, `Audio M4A`), progress bar, cancel, savings %, Save to Photos & Share.
- **IPTV, M3U & Xtream Codes:** M3U URL parser, Xtream Live/Movies/Series + Seasons/Episodes picker, 120-item paginated filtering, XMLTV EPG parser, custom HTTP headers & Proxy settings (`HTTP`/`SOCKS5`).
- **Private Vault:** Face ID / Touch ID (`LAContext`) + SHA-256 PIN lock with backup-excluded sandbox storage.
- **About Page:** Exact credit, **Contact Developer (`@Gautamkumar718`)** and **Support Open-Source Development** donation button via Telegram.

## Format Compatibility Note
Uses native Apple **AVFoundation** (`AVPlayer` / `AVAssetExportSession`) so CI builds cleanly without external binary pods. Supports **MP4, MOV, M4V, HLS (`.m3u8`), FairPlay DRM, AAC, ALAC, FLAC, MP3, WAV**, and external **SRT/WebVTT** captions. Legacy containers such as **MKV/AVI/WMV** may require remuxing to MP4/MOV on iOS.
