# Cassette

> A native iOS and macOS client for Subsonic, OpenSubsonic, and Navidrome servers. Built for people who self-host their music.

[![License: MPL 2.0](https://img.shields.io/badge/license-MPL--2.0-brightgreen.svg)](LICENSE)
[![Release](https://github.com/CassetteLab/cassette/actions/workflows/release.yml/badge.svg)](https://github.com/CassetteLab/cassette/actions/workflows/release.yml)
[![Platform](https://img.shields.io/badge/platform-iOS%2026%2B%20%7C%20macOS%2015%2B-blue.svg)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6-orange.svg)](https://swift.org)


---

## Screenshots

| Home | Album | Player | Playlist | Artist |
|------|-------|--------|----------|--------|
| ![](docs/screenshots/home.jpeg) | ![](docs/screenshots/album.jpeg) | ![](docs/screenshots/player.jpeg) | ![](docs/screenshots/playlist.jpeg) | ![](docs/screenshots/artist.jpeg) |

---

## What is Cassette?

Cassette is a native Swift / SwiftUI music client for iOS and macOS, built for people who run their own music server. It speaks the Subsonic and OpenSubsonic API, so it works with Navidrome and any other compliant server.

It's a pure streaming client for *your* library — no accounts, no subscriptions, no tracking. Your music stays between your device and your server. The iOS app is distributed via TestFlight; the macOS app ships as a notarized build through Homebrew.

Licensed under MPL-2.0.

---

## Features

**Listening**
- Native iOS 18+ / macOS 15 client, with a Liquid Glass design language on iOS 26 (graceful Material fallback on iOS 18)
- Background playback with lock screen and Control Center controls, plus AirPlay
- True offline mode: download albums, playlists, or individual tracks
- Playback powered by the AudioStreaming engine — FLAC, MP3, AAC, WAV, and Ogg/Vorbis
- Persistent playback session — pick up where you left off after relaunching
- Lyrics support
- Shuffle, repeat, and full queue management

**Library**
- Browse by playlists, artists, albums, downloads, and favorites
- Pinned albums and playlists on the home screen
- Recently added (online) and recently downloaded (offline)
- Full-text search across your library
- Favorites synced with your server (star / unstar)
- **Cassette Wrapped** — a yearly recap of your listening

**Integrations & extras**
- **ListenBrainz** — scrobble your listens and surface recommendations (fresh releases, similar artists)
- **Home-screen widgets** (iOS)
- **Discord Rich Presence** — *experimental / pre-alpha*; shows your now-playing in Discord through the companion helper, [cassette-discord-rpc](https://github.com/CassetteLab/cassette-discord-rpc)

**Server & privacy**
- Subsonic and OpenSubsonic API, with OpenSubsonic extensions where available
- Custom HTTP headers for servers behind a reverse proxy (Cloudflare Access, Authelia, etc.)
- Credentials stored only in the iOS / macOS Keychain — zero tracking, zero analytics, all traffic direct to your server

---

## Installation

### macOS — Homebrew

```bash
brew trust CassetteLab/cassette
brew tap CassetteLab/cassette
brew install --cask cassette
```

This installs the notarized `Cassette.app`.

### iOS — TestFlight

Join the beta: <https://testflight.apple.com/join/pxCpfpxF>

### Build from source

1. **Requirements**
   - macOS 15 or later with Xcode 26 or later
   - A Subsonic / OpenSubsonic / Navidrome server to connect to
   - An Apple Developer account (the free tier works for personal device builds)

2. **Clone and open**
   ```bash
   git clone https://github.com/CassetteLab/cassette.git
   cd cassette
   open Cassette.xcodeproj
   ```
   Swift Package Manager resolves the dependencies (SwiftSonic and AudioStreaming) automatically — no extra setup.

3. **Sign and run**
   - Select your team in Signing & Capabilities
   - Choose an iOS 18+ device/simulator or **My Mac**
   - Build and run (⌘R)

4. **First launch**
   - Cassette prompts for your server URL, username, and password
   - If your server sits behind a reverse proxy that needs custom request headers, expand **Advanced** and add them
   - Tap **Connect** — Cassette verifies the connection and stores credentials in the Keychain

### 在 iPhone 上使用个人签名运行小熊音乐

打开 `Cassette.xcodeproj`，在 Xcode 顶部选择 **Cassette** 和你的 iPhone，然后按 **⌘R**。默认的 Debug 真机运行只安装音乐主 App，签名使用 `com.anxiong.cassette.b`。同一 Team 下已经安装的 `.b` 版可直接覆盖，保留离线歌曲。如果上一次构建带有 Widget，更新工程后仍在安装日志中看到旧的 `.appex`，可先执行一次 **Product → Clean Build Folder**（**⇧⌘K**），再按 **⌘R**。

如需通过脚本单独安装主 App，先在 Xcode 中为 **CassettePersonal** 配置原来的 Team，退出 Xcode 后在仓库根目录执行以下命令。

```bash
bash ./refresh-cassette-signing.sh --personal
```

### 在 iPhone / iPad 上刷新开发签名

续签会从当前检出的代码重新编译，并覆盖手机上相同 Bundle ID 的 App。健康功能曾只保存在 `v1.4_health` 分支，旧版 `main` 不含此模块；切换分支后续签可能因此替换掉健康版。更新前请核对 `git status --short --branch`、`git log -1 --oneline` 和 `git ls-files Cassette/Features/Health/HealthRootView.swift`，最后一条应显示文件路径。不要仅凭 App 版本号判断是否包含健康功能。

包含健康功能的构建可通过 **我的 → 列表顶部「健康数据与同步」** 或右上角 **「健康数据」** 进入，再点健康页右上角齿轮打开同步设置；`Cassette` 与 `CassettePersonal` 两种 iPhone 构建均支持。详见 [使用说明](how_use.md)。

需要桌面小组件时，运行根目录的 [`refresh-cassette-signing.sh`](refresh-cassette-signing.sh)。脚本默认构建带 Widget 的 **Cassette**，备份匹配的描述文件，验证主 App（`com.anxiong.cassette.b`）和 Widget（`com.anxiong.cassette.b.widgets`）的签名，再覆盖安装到指定真机。此方式需要开发账号能为两个 App ID 签名。

**准备：** 使用 Xcode 26+，在 Xcode Settings → Accounts 登录原来的 Apple 账号；
在 Cassette target 保留原来的 Team、Bundle Identifier，并开启 Automatically manage signing。
保存工程后按 **Command + Q 完全退出 Xcode**，连接并解锁手机，确认已信任此 Mac、开启开发者模式。
脚本还需要 `python3`；依赖由 Swift Package Manager 按仓库的 `Package.resolved` 解析。

在仓库根目录执行：

```bash
git switch main
git pull --ff-only origin main
bash ./refresh-cassette-signing.sh
```

仅有一台可用真机时自动选中。连接多台设备时，脚本会列出 UDID，然后可指定：

```bash
bash ./refresh-cassette-signing.sh "$PWD" "你的设备UDID"
```

也可设置 `CASSETTE_DEVICE_ID`，或在其他目录通过脚本的绝对路径运行；省略项目目录时，
始终使用脚本所在的仓库根目录。查看帮助：`bash ./refresh-cassette-signing.sh --help`。

如果普通重签仍复用旧描述文件、到期时间没有延长，可显式启用 **强制续签**：

```bash
bash ./refresh-cassette-signing.sh --force-renew "$PWD" "你的设备UDID"
```

`--force-renew` 与 `--personal` 可以组合、顺序不限；只给主 App 续签时使用：

```bash
bash ./refresh-cassette-signing.sh --personal --force-renew "$PWD" "你的设备UDID"
```

| 模式 | 本地描述文件处理 |
| --- | --- |
| 普通重签（默认） | 备份并保留原文件，Xcode 仍可复用符合要求的缓存。 |
| `--force-renew` | 备份成功并写入恢复清单后，移走匹配的专用缓存，再请求签名与重新构建。 |
| `--personal --force-renew` | 仅处理主 App 的专用缓存，不处理 Widget 或其他子标识。 |

脚本从 **主 App 实际构建配置**读取 Bundle ID 和 Team，不使用工程文件中出现的第一条 Team。
只处理该 Team 下主 App 及其明确子标识的描述文件，保留其他 App、其他 Team、符号链接和共享通配描述文件。
同时检查 `~/Library/Developer/Xcode/UserData/Provisioning Profiles` 和
`~/Library/MobileDevice/Provisioning Profiles`，防止另一处缓存仍有旧文件。
现有桌面 `Cassette-Profiles-*` 目录无需传入或恢复；本次备份和日志会写到新的
`~/Desktop/Cassette-Profiles-时间戳-PID/`，其中包含 `profile-manifest.json`、`baseline.json`，
以及执行到对应步骤时的 `build.log`、`install.log` 和 `signing-result.json`。

强制模式在备份、构建、验证、安装失败或收到 Ctrl+C / TERM / HUP 时，自动恢复已移走的文件。
恢复不会覆盖原路径已存在的文件（包括 Xcode 重新生成的文件），所有备份均保留。
若系统强制终止进程而未能执行恢复，可按 `profile-manifest.json` 的 `backup` / `original`
映射手动恢复；自动恢复失败时也会明确提示。安装成功后保留新缓存，不把旧文件搬回。

它使用 `-allowProvisioningUpdates` 请求 Apple 更新签名资产，清理专用构建输出后重新编译，
并检查实际安装包及其 Widget 的 Bundle ID、Team、设备和描述文件到期时间。
任何构建或校验失败都会停止安装。脚本不会卸载 App、撤销证书、改写工程签名配置，
也不会清理全局 SPM 缓存；请保持原 Team 和 Bundle ID，使用覆盖安装保留现有数据。

| 退出码 | 结果 |
| --- | --- |
| `0` | 重新签名并安装完成；打印实际到期时间。有完整旧记录时会比较有效期，否则明确说明无法比较。 |
| `1` | 配置检查、构建、签名校验或设备安装失败，按终端信息和日志处理。 |
| `2` | 安装完成，但 App 与 Widget 组合的有效期没有超过本机旧记录，不能据此认定已续期。 |

最终期限由 Apple 签发的描述文件决定。脚本分别打印主 App 和 Widget 的日期，并按最早到期时间报告；
`--force-renew` 不保证获得更晚的期限或重置为七天，强制模式也可能返回退出码 `2`。
普通模式返回 `2` 时会建议添加此选项；强制模式返回 `2` 时会说明已请求但尚未确认续期。
手机上「我的 → 签名有效期」显示的是主 App 的到期日期，可点击「重新检查签名与提醒」读取新安装包的信息。
本脚本面向 iOS 开发签名，与 macOS Developer ID 发布签名流程无关。

Apple 说明自动签名仅在本地找不到满足要求的描述文件时才请求新文件，参见
[自动签名缓存处理说明](https://developer.apple.com/help/account/provisioning-profiles/edit-download-or-delete-profiles/)。
Xcode 16 起采用新的缓存路径并继续读取旧路径，参见
[Xcode 16 Release Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-16-release-notes)。

---

## Requirements

- iOS 18 or later, or macOS 15 (Sequoia) or later
- A running Subsonic, OpenSubsonic, or Navidrome server

---

## Server compatibility

Cassette works with any server that implements the Subsonic / OpenSubsonic API, and uses OpenSubsonic extensions where available. [Navidrome](https://www.navidrome.org) is the recommended and primary-tested server.

If your server implements the Subsonic API and something doesn't behave, [open an issue](https://github.com/CassetteLab/cassette/issues).

---

## Architecture

For developers curious about the internals:

- **UI** — SwiftUI views with `@Observable @MainActor` view models; no business logic in views.
- **Services** — Swift actors (`PlayerService`, `LibraryService`, `DownloadService`, `FavoritesService`, `NowPlayingService`, …) with no SwiftUI / UIKit imports.
- **Playback** — the [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) engine, wired to `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` for lock screen, Control Center, and AirPlay.
- **Subsonic API** — [SwiftSonic](https://github.com/CassetteLab/swiftsonic) (same author, separate repo, MIT) handles all Subsonic / OpenSubsonic communication.
- **Persistence** — SwiftData for app data (downloads, playlists, favorites cache); Keychain for credentials.
- **Concurrency** — Swift 6 strict concurrency, `Sendable` throughout, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`.
- **Dependencies** — SwiftSonic and AudioStreaming (which brings Ogg/Vorbis binary frameworks for lossless decoding). That's the full list.

---

## Documentation

Architecture decisions, technical notes, audits, and release runbooks live in the
**[CassetteLab knowledge vault](https://github.com/CassetteLab/obsidian)** — an Obsidian
vault versioned with Git, shared across the whole ecosystem.

Anything that explains **why** a choice was made lives there rather than in this repo,
including the CarPlay readiness audit and the release process (previously `docs/`).
`README.md`, `CONTRIBUTING.md`, `SECURITY.md`, and `LICENSE` stay here.

> The vault is private to the organisation — open an issue if you need access.

---

## Roadmap

Cassette is built incrementally, one theme per release.

- **v1.8 — Widgets** ✅ shipped
- **v2.0 — CarPlay** (in progress)

For the full roadmap and discussion, see [GitHub Discussions](https://github.com/CassetteLab/cassette/discussions).

---

## Links & support

- Website — [getcassette.app](https://getcassette.app)
- Feedback / bug reports — [support@getcassette.app](mailto:support@getcassette.app) · [GitHub Issues](https://github.com/CassetteLab/cassette/issues)
- Ideas & discussion — [GitHub Discussions](https://github.com/CassetteLab/cassette/discussions)
- Support development — [Ko-fi](https://ko-fi.com/mathieudbrt)

---

## Contributing

Contributions are welcome. A few things before you start:

- **Discuss before coding** — open an issue or discussion before working on a feature, especially architectural changes. A PR that contradicts a design decision may be closed.
- **Match the existing style** — Swift 6 strict concurrency, no Foundation / UIKit leakage outside the service layer, dependencies kept minimal (SwiftSonic + AudioStreaming).
- **Test on real devices** — audio playback and Liquid Glass effects behave differently in the Simulator.
- **Conventional commits** — `feat`, `fix`, `refactor`, `docs`, `chore`, etc.

---

## License

Cassette is licensed under [MPL-2.0](LICENSE).

- You can use, study, modify, and redistribute the source.
- Modified files stay under MPL-2.0; you may combine them with proprietary code in a Larger Work.
- The distributed builds (Homebrew, TestFlight) are the same source, signed for convenience.

Dependencies: [SwiftSonic](https://github.com/CassetteLab/swiftsonic) (MIT) and [AudioStreaming](https://github.com/dimitris-c/AudioStreaming) by Dimitris C. (MIT) — both compatible with MPL-2.0.

> Code prior to commit 21f9227 was licensed under GPL-3.0-or-later.

---

## Acknowledgments

- The [Navidrome](https://www.navidrome.org) team for an excellent self-hosted music server
- The [OpenSubsonic](https://opensubsonic.netlify.app) community for modernizing the Subsonic API
- Substreamer, Ultrasonic, and Symfonium for raising the bar on what a self-hosted music client should feel like

---

Built by [Mathieu Dubart](https://github.com/MathieuDubart).

## Star History

<a href="https://www.star-history.com/?repos=Mathieudubart%2FCassette&type=timeline&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=Mathieudubart/Cassette&type=timeline&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=Mathieudubart/Cassette&type=timeline&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=Mathieudubart/Cassette&type=timeline&legend=top-left" />
 </picture>
</a>
