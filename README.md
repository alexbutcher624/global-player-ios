# Global Player for iOS & iPadOS (v2.0.0)

Native SwiftUI media player for iPhone & iPad (`iOS 16.0+`), engineered with a **dual playback engine**:

- **Built-in VLCKit 3.6.6 (`libVLC` + `FFmpeg`)** — plays MKV, AVI, MPEG-TS (`.ts`), FLV, WMV, WebM, MOV, FLAC, Opus, OGG, AC3, E-AC3, DTS, WMA, RTSP, RTMP, MMS, UDP, SMB, FTP, SFTP, and IPTV playlists directly inside the app with real **10-band EQ**, **up to 200% volume boost**, custom HTTP headers (`User-Agent`, `Referer`, `Cookie`), proxy support, hardware decoding toggle, deinterlacing, audio/subtitle sync delay, and frame snapshots.
- **Native Apple `AVPlayer` + `AVPictureInPictureController`** — plays Photo Library videos, Device Music Library songs, MP4/MOV/M4V, and FairPlay HLS with smooth hardware **Auto-PiP**.

## Key Features
- **Automatic Device Media Detection**: Photo Library videos (`PHAsset`), Device Music Library local songs (`MPMediaQuery`), persistent security-scoped Linked Folders (Files app / iCloud Drive), and sandbox `Documents/`.
- **IPTV & Streams**: M3U/M3U8 & Xtream Codes with automatic `.ts` ↔ `.m3u8` live fallback, `#KODIPROP` & `#EXTVLCOPT` parsing, pipe-syntax header parsing (`url|User-Agent=...&Referer=...`), Series episodes, XMLTV EPG viewer, Favorites, and SMB/FTP/SFTP/WebDAV quick launcher.
- **Pro Video Player**: Live `VLC` / `AVPlayer` engine switcher, pinned subtitles outside zoom/pan, unified swipe gestures (brightness / volume boost 200% / seek / pinch-zoom / long-press 2×), customizable shortcut pills, A–B repeat, loop modes, sleep timer, and Kids Lock.
- **Tools**: Video & Audio Compressor (`AVAssetExportSession`), Private Vault (Face ID + SHA-256 PIN), 10-band VLC Equalizer, Scoped Search with prefix-free history, 14 Studio themes + Adaptive/Dark/Light/AMOLED with **Plus Jakarta Sans**.

## Honest iOS Platform Notes
- **DRM (Widevine L1 / PlayReady)**: Apple does not provide Widevine L1 or PlayReady hardware CDMs/TEEs on iOS/iPadOS. FairPlay HLS is supported natively via `AVPlayer`. ClearKey metadata is parsed and displayed in Stream Diagnostics; libVLC 3.6 does not ship a full W3C CENC ClearKey CDM for encrypted DASH segments.
- **PiP**: Native Apple Picture-in-Picture works in `AVPlayer` mode; `VLC/FFmpeg` playback supports continuous background audio and lock-screen controls.
- **App Sandbox**: iOS requires explicit permission for Photos, Music Library, and external folders (linked once via Files app and auto-rescanned on launch).

## Credits
**Developed by Gautam Jangid .**
Contact & support open source on Telegram: [@Gautamkumar718](https://t.me/Gautamkumar718)

*Global Player is a media player only and does not provide any content.*
