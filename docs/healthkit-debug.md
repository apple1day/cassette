# Cassette HealthKit 调试分支

基于 main 的音乐播放器和签名修复，集成 Apple Watch / iPhone 健康数据读取。

- `Cassette` 和 `CassettePersonal` 两个 iPhone scheme 均支持健康数据。使用原 Team 和 Bundle ID `com.anxiong.cassette.b` 即可覆盖安装原 App。
- 在所选 target 的 Signing & Capabilities 中确认 HealthKit 和 Background Delivery。签名团队和描述文件需要支持这两项能力。
- 在 iPhone 上打开「我的」，点设置页顶部的「健康数据」，再点「连接 Apple 健康」，选择允许读取的数据。
- 默认服务地址：http://192.168.168.2:8787；可在同步设置修改。自动上传默认关闭。
- 局域网 HTTP 无加密且服务免 Token，只用于可信私有网络，勿暴露公网。公网地址需 HTTPS。
- 真机需解锁、允许本地网络；授权后无数据时检查健康 App 的读取权限和 Apple Watch 同步。
- 不必先卸载原 App，以免丢失下载和登录信息。
- 签名刷新脚本保留原描述文件，不会主动移走。
- 尚未在当前环境验证 Xcode 真机构建或访问私有同步服务器。
