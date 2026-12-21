# NOVEDIA v4.5

Native iOS video enhancer with **Anti-Compression Method (OQM Silent-Tail, MIT)** and **Direct TikTok Upload via Zernio API (BYOK Keychain)**.

## Recommended Specs & Limits
- **Resolution:** Up to `1080p` (`1080×1920` vertical)
- **Frame Rate:** Up to `60 fps`
- **File Size Limit:** `< 100 MB` (optimal for fast, reliable upload)
- **Max Bitrate Ceiling:** Up to `30 Mbps`

## Output Video Codec (Settings)
- **H.264 Anti-Lag (Default • Recommended):** High Profile, `~12 Mbps`, `0.5s GOP` in a single VideoToolbox hardware pass for smooth, lag-free TikTok playback.
- **HEVC Max:** High-bitrate archive (`~24 Mbps`) for maximum raw detail.

## Key Features
- **GPU Metal Engine:** Single unified hardware-accelerated Metal pipeline with punchy HD color grading and anti-glitter edge sharpening.
- **Raw Original Import:** Reads full-quality original videos from iOS Photos (`PHPickerViewController .current`) and Files without silent iOS re-compression.
- **Anti-Compression Method (OQM Silent-Tail • MIT):** Binary MP4 patch preserving quality without re-encoding.
- **Direct Upload (Zernio API BYOK):** Streams directly from temporary storage to TikTok (Draft / Public / Private) with your personal API key stored securely in iOS Keychain.

## Installation (iOS)
1. Download the latest `Novedia.ipa` artifact from GitHub Actions.
2. Sideload using **Scarlet** on iPhone (iOS 16.0+).
3. Open **Settings** in Novedia to choose your codec and optionally link your Zernio API key.

## License & Attribution
- Licensed under the **MIT License** (`LICENSE`).
- OQM Silent-Tail module adapted under MIT License (`naveen-gunawardana/open-quality-method` & `buwryme/tiktok-lossless-upload`).

### Fix Lag Novedia Engine (Codec Toggle)
- **Checked (Default):** Uses **H.264 Anti-Lag** (~12 Mbps, Main Profile, 0.5s GOP, True Faststart, Rec.709) for smooth TikTok feed playback.
- **Unchecked:** Switches to **HEVC Max** (~24 Mbps) for maximum high-bitrate detail.
- **Always-On Anti-Compression & Clean Metadata:** OQM Silent-Tail runs automatically in the background, source AI/editor metadata is stripped, and clean `Novedia` metadata is embedded.
