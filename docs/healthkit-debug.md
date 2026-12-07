# Cassette 健康数据与同步

基于 main 的音乐播放器和签名修复，集成 Apple Watch / iPhone 健康数据读取。

- `Cassette` 和 `CassettePersonal` 两个 iPhone scheme 均支持健康数据。使用原 Team 和 Bundle ID `com.anxiong.cassette.b` 即可覆盖安装原 App。
- 在所选 target 的 Signing & Capabilities 中确认 HealthKit 和 Background Delivery。签名团队和描述文件需要支持这两项能力。
- 在 iPhone 上打开「我的」，点列表顶部的「健康数据与同步」或右上角的「健康数据」，再点「连接 Apple 健康」，选择允许读取的数据。健康页右上角齿轮打开「设置与同步」。
- 默认服务地址：http://192.168.168.2:8787；可在同步设置修改。自动上传默认关闭。
- 局域网 HTTP 无加密且服务免 Token，只用于可信私有网络，勿暴露公网。公网地址需 HTTPS。
- 真机需解锁、允许本地网络；授权后无数据时检查健康 App 的读取权限和 Apple Watch 同步。
- 不必先卸载原 App，以免丢失下载和登录信息。
- 签名刷新脚本默认保留原描述文件；可选 `--force-renew` 会先备份，再移走当前 App 的专用缓存描述文件，请求重新签发。具体命令见根目录 `how_use.md`。
- CI 检查无签名构建与健康能力配置；实际设备签名、健康授权和私有同步服务器仍需在真机验收。

## 更新后找不到入口

2026-12-07 排查发现，健康功能及顶部入口此前只合入 `v1.4_health`（`51f89ac`），而当时的 `main`（`93ef832`）及强制续签分支均不含 `Cassette/Features/Health`。README 的续签步骤会切到 `main`，脚本随后以相同 Bundle ID 重新编译并覆盖安装，导致健康版被无健康版本替换。两个分支显示的 App 版本号相同，不能单凭版本号区分。

本次将健康分支、入口修复与强制续签功能整合到同一版本，保留已有签名使用说明，并增加列表顶部入口。两个 iPhone target 的 Debug / Release 共用 `CASSETTE_HEALTHKIT` 和健康 entitlements 配置。入口不依赖健康授权、数据是否为空或同步服务是否在线。

安装前在仓库根目录执行 `git status --short --branch`、`git log -1 --oneline`、`git ls-files Cassette/Features/Health/HealthRootView.swift`，确认当前代码含健康模块。若本地仍为旧分支，先更新到已整合健康功能的提交；续签脚本不会自动切换分支或下载新代码。
