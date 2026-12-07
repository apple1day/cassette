# Cassette 使用说明

## 健康数据与同步

打开 **我的 → 列表顶部「健康数据与同步」**，或点击右上角 **「健康数据」**。进入健康页后，点右上角齿轮打开 **「设置与同步」**；可授权读取 Apple 健康、配置服务地址、同步今日数据及回补最近 7 天。

续签会重新编译并覆盖安装**当前分支**的代码。安装前可核对代码来源：

```bash
git status --short --branch
git log -1 --oneline
git ls-files Cassette/Features/Health/HealthRootView.swift
```

最后一条应输出健康页面的文件路径；没有输出说明当前分支不含健康功能。`Cassette` 和 `CassettePersonal` 都支持健康入口，是否已授权或能否连上同步服务不影响入口显示。不同分支可能使用相同版本号，请同时核对提交记录。

## 给 xiong 手机刷新签名

先保存工程并按 **Command + Q** 完全退出 Xcode；手机保持解锁，已信任此 Mac 并开启开发者模式。

在本地 `b_cassette` 仓库根目录执行普通重签：

```bash
bash refresh-cassette-signing.sh . 00008110-00016DD90AD8401E
```

- 第一个参数 `.` 表示当前项目目录，不要省略。
- 第二个参数是 **xiong** 的 UDID；同时连接多台设备时，也会指定安装到 xiong。
- 使用 `bash` 执行。

普通模式会备份并保留缓存中的描述文件、重新构建签名，然后覆盖安装到手机。

## 仍然使用旧描述文件时：强制续签

```bash
bash refresh-cassette-signing.sh --force-renew . 00008110-00016DD90AD8401E
```

强制模式先备份，再移走两个 Xcode 缓存目录中当前 Team 下 Cassette 主 App 及其子标识的专用描述文件，重新联网请求签名。
其他 App、其他 Team 和共享通配描述文件会保留。备份、恢复清单和日志在本次新建的桌面 `Cassette-Profiles-*` 目录中。
构建、校验、安装失败或正常中断时会自动恢复；原路径已有新文件时不覆盖，旧备份仍保留。

只安装主 App、不带 Widget 时可组合使用（此时仅处理主 App 的描述文件）：

```bash
bash refresh-cassette-signing.sh --personal --force-renew . 00008110-00016DD90AD8401E
```

以脚本最后输出的实际到期时间为准。显示“有效期已延长”表示已确认续期；显示“有效期未超过……”表示已重新签名并安装，但尚未确认续期。
`--force-renew` 不能保证 Apple 重置为七天；有效期未延长时仍返回退出码 `2`。

安装后可在 App 的 **我的 → 签名有效期 → 重新检查签名与提醒** 中查看。
