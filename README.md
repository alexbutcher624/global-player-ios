# Global Player for iOS & iPadOS (v6.1.0)

Native SwiftUI media player for iPhone & iPad (`iOS 16.0+`), powered by the unified **Global Engine** — zero manual decoder switches.

## What's New in v6.1.0
- **Stream & Playlist Quality Selection (Highest Default)**: Parses `#EXT-X-STREAM-INF` variants from HLS `.m3u8` and ClearKey DASH master playlists (`4K`, `1080p`, `720p`, `480p`, `360p`) with live `preferredPeakBitRate` + `preferredMaximumResolution` switching, fallback adaptive tiers for remote streams, top-bar Quality pill, shortcut pill, and Quality section in both sheets.
- **Night Mode & Software Screen Dimmer**: Warm amber eye-comfort overlay + extra software dimming (`0%–75%`) below minimum iOS brightness, quick presets (`Off`, `Dim 30%`, `Dim 50%`, `Night Warm`, `Ultra Dark`), quick Moon toggle in player top bar, and matching Settings controls (stored with backwards-compatible keys so saved playlists never reset).
- **Clean Swipe & Buffering UI**: Controls overlay hides completely while swiping (showing only a sleek seek/brightness/volume progress HUD), and center Play/Pause/Forward/Backward buttons stop showing while buffering, swiping, holding 2×, or double-tapping.
- **Carried forward from v6.0.0**: Automatic play (`playImmediately(atRate:)` + watchdog), sequential resilient Xtream Movies & Series loading + tab lazy-loading, and native `AVPlayer` System PiP for Xtream Movies & Series.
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
