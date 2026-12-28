# Global Player for iOS & iPadOS (v3.0.0)

Native SwiftUI media player for iPhone & iPad (`iOS 16.0+`), powered by the unified **Global Engine** — zero manual decoder switches.

## What's New in v3.0.0
- **On-Device ClearKey DASH (`.mpd`) Decryptor** (`DashClearKeyProxy.swift`): Pure-Swift local HTTP server (`Network.framework`) + ISO BMFF (`cenc` AES-128-CTR / `cbcs` AES-128-CBC) decryptor (`CommonCrypto`) transmuxing ClearKey & clear DASH streams straight to local HLS fMP4 inside the app! Supports Hex `KID:KEY`, `KID:KEY:IV`, Base64/Base64URL, W3C ClearKey JSON, and remote license URLs.
- **Stalker / Ministra Portal (MAG250/254/270)** (`StalkerClient.swift`): Full MAC-address handshake, endpoint auto-probing, Live/VOD loading, and on-demand `create_link` stream token resolution.
- **All IPTV Formats**: M3U/M3U8 (with quoted-comma-safe `#EXTINF` parser), Xtream Codes (`.ts` ↔ `.m3u8` auto-fallback), Stalker Portal (MAC), Raw Snippet Paste, `.pls`, `.xspf`, XMLTV EPG guide with live progress bars, and `SMB`/`FTP`/`SFTP`/`WebDAV`.
- **Fixed Player Bugs**: Eliminated single-tap 2× speed bug (true 450ms delayed hold-to-2× that cancels on tap/drag) and eliminated stuck buffering spinner (time-tick clearing + stall debounce + `timeControlStatus`).
- **Unified Global Engine**: Multi-step silent auto-recovery chain (primary → alternate container `.ts`↔`.m3u8` → secondary pipeline → alternate IPTV User-Agent) with zero raw VLC/AVPlayer buttons exposed.

## Honest iOS Platform Notes
- **ClearKey & FairPlay:** Both supported natively on-device.
- **Widevine L1 & PlayReady:** Apple does not ship Widevine L1 or PlayReady hardware CDMs/TEEs on iOS/iPadOS, so no iOS player can decrypt those.
- **App Sandbox:** iOS requires explicit permission for Photos/Music Library and one-time folder linking in Files.

## Credits
**Developed by Gautam Jangid .**
Contact & support open source on Telegram: [@Gautamkumar718](https://t.me/Gautamkumar718)

*Global Player is a media player only and does not provide any content.*
