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

## 统一检查三个 App 的签名到期时间

统一检查入口位于 [vrPlay 仓库](https://github.com/apple1day/vrPlay)，用于汇总 vrPlay、NiceVideos（含 iOS 15 版）和 Cassette。拉取 vrPlay 中的统一检查工具后，按该仓库 `how_use.md` 的“统一签名到期检查”说明运行。

本仓库的 `refresh-cassette-signing.sh` 在**真机安装成功之后**，调用 `scripts/signing_receipt.py` 记录本次实际构建包、已选设备、主 App 和扩展的签名期限。默认记录目录是 `~/Library/Application Support/AppSigningMonitor`；可通过环境变量 `SIGNING_MONITOR_DIR` 指定其他目录，续签与检查工具须使用同一个目录。记录文件留在本机，不提交到 Git。

- 普通重签、`--force-renew` 和 `--personal` 都会在安装成功后更新记录；检查工具汇总主 App 与 Widget 的描述文件和实际签名证书，以最早到期的一项为准。
- 安装成功但有效期没有延长时，也会更新本次安装记录；脚本仍返回 `2`，表示“未延长”，不代表安装失败。
- 构建、校验或安装失败不会写入新的安装成功记录。记录写入失败仅打印警告，保留原记录，不改变本次安装结果或恢复旧描述文件。
- 若已成功安装，但部分签名资料无法完整读取，会保留本次安装证据并在统一检查中标记为需复核，不会报告为期限正常。
- 桌面备份中的 `signing-result.json` 是安装前的构建校验结果，不能作为“已安装成功”的证明。统一工具的安装记录也只反映该脚本最后一次确认成功的安装；若之后通过 Xcode 或其他方式重新安装，应在 App 内重新核对。

`scripts/signing_receipt.py` 与 vrPlay 统一检查工具共用相同格式；它负责记录期限，不负责续签或撤销证书。
