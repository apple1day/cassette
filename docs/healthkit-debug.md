# Cassette HealthKit 调试分支

基于 main 的音乐播放器和签名修复，集成 Apple Watch / iPhone 健康数据读取。
- 使用 Cassette scheme 和 iPhone 真机；主 App Bundle ID 保持 com.anxiong.cassette.b。
- Signing & Capabilities 使用原 Team，并确认 HealthKit 和 Background Delivery 权限；签名团队须支持这些能力。
- CassettePersonal 保留原来的纯音乐签名方式，不显示健康入口。
- App 内进入设置 → 健康数据 → 连接 Apple 健康；在系统授权界面选择读取的数据。
- 默认服务地址：http://192.168.168.2:8787；可在同步设置修改。自动上传默认关闭。
- 局域网 HTTP 无加密且服务免 Token，只用于可信私有网络，勿暴露公网。公网地址需 HTTPS。
- 真机需解锁、允许本地网络；授权后无数据时检查健康 App 的读取权限和 Apple Watch 同步。
- 不必先卸载原 App，以免丢失下载和登录信息。
- 签名刷新脚本保留原描述文件，不会主动移走。
- 尚未在当前环境验证 Xcode 真机构建或访问私有同步服务器。
