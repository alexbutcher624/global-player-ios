# Global Player for iOS & iPadOS (v6.0.0)

Native SwiftUI media player for iPhone & iPad (`iOS 16.0+`), powered by the unified **Global Engine** — zero manual decoder switches.

## What's New in v6.0.0
- **Automatic Play Fix**: Streams now begin continuous playback immediately with `automaticallyWaitsToMinimizeStalling = true`, `playImmediately(atRate:)` on `.readyToPlay` (observing `[.initial, .new]`), `userRequestedPause` guards, and an auto-play watchdog — eliminating streams freezing on the first frame until toggling Play/Pause.
- **Xtream Codes Movies & Series Fix**: Sequential polite API requests (preventing `max_connections = 1` drops), 90s timeout with retries (`makeXtreamSession()`), support for JSON arrays, ID-keyed dictionaries, wrapped JSON objects, UTF-8 BOM/warning stripping, `get.php` URL parsing, per-category fallback, and automatic lazy-loading when opening an empty Movies or Series tab.
- **Movies & Series System PiP Fix**: Apple-native formats (`.mp4`, `.m4v`, `.mov`, `.m3u8`) from Xtream Movies & Series now route directly to the hardware `AVPlayer` pipeline for genuine Apple System Picture-in-Picture & Auto-PiP on minimize (plus seamless promotion from the universal pipeline if needed).
- **ClearKey DASH (`.mpd`) On-Device Decryptor**: `DashClearKeyProxy.swift` with monotonic `<SegmentTimeline>` sequencing, full live tail preservation, proactive 1.8s refresh loop, safe `#EXT-X-START` clamping, and 40-segment LRU cache.
- **Stalker / Ministra Portal (MAG), M3U/M3U8, PLS, XSPF, XMLTV EPG, SMB/FTP/SFTP/WebDAV**: Full IPTV support, zero-lag indexed search, cumulative double-tap seek (`-10s`/`+10s`), live video adjustments, bookmarks, and Xtream account info bar.

## Honest iOS Platform Notes
- **ClearKey & FairPlay:** Both supported natively on-device.
- **Widevine L1 & PlayReady:** Apple does not ship Widevine L1 or PlayReady hardware CDMs/TEEs on iOS/iPadOS, so no iOS player can decrypt those.
- **App Sandbox:** iOS requires explicit permission for Photos/Music Library and one-time folder linking in Files.

## Credits
**Developed by Gautam Jangid .**
Contact & support open source on Telegram: [@Gautamkumar718](https://t.me/Gautamkumar718)

*Global Player is a media player only and does not provide any content.*
