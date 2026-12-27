# DSH DroidLink

把电脑上的 [DeepSeek Harness（DSH）](https://github.com/deepseek-ai/DeepSeek-Harness) 接到安卓手机上：**随时看进度、回问题、接着对话、完成通知**。

DSH DroidLink 由运行在电脑端 DSH 里的插件和 `flutter_app/` 下的 Flutter 安卓客户端组成。模型、工作区、凭据和会话记录仍留在电脑上，手机只是你的远程入口。

## 功能

- 手机端查看会话进度、思考与工具执行状态
- 手机回复 Ask 提问、处理审批、继续对话
- 会话列表、项目与工作区切换、新建会话
- 已上传文件、已安排任务、资料空间浏览
- 分享只读链接、应用锁（生物识别）、桌面快捷方式
- 内置扫码配对、局域网 / Tailscale / 公网隧道 / 自建中继等连接方式
- 可选的 A/B 端协作、远程窗口和通知渠道

## 安装插件

在电脑端安装插件（`web` 是默认 Profile 名，使用其他配置档时替换成你的名字）：

```bash
# 从 GitHub 仓库安装（推荐）
dsh plugin --profile web add github:KK-SUPERstar/dsh-droidlink

# 或从本地源码目录安装，便于开发调试
dsh plugin --profile web add C:\path\to\dsh-droidlink
```

> 本项目尚未发布到 npm 官方源，请不要使用上游项目的 npm 包名或安装地址。只安装你信任的来源。

安装完成后重启或重新加载 DSH。插件启动成功时，控制台会出现 `[dsh-droidlink] 已启动` 日志；在 DSH 设置页能看到「遥控设置」标签、连接地址与二维码。

环境要求：Node.js `^22.19.0 || >=24.0.0`，DSH `>=0.1.5-rc.2 <0.4.0`。

## 连接手机

1. 启动电脑上的 DSH。
2. 打开 DSH 设置页 →「遥控设置」，确认局域网或公网地址和二维码。
3. 在手机浏览器打开地址并配对；或安装下面的安卓客户端扫码连接。
4. 首次配对后按需开启应用锁或桌面快捷方式。

同一 Wi-Fi 优先用局域网地址；出门在外可用 Tailscale、Cloudflare 隧道或自建中继。启用公网入口前，请确认你了解其暴露范围。

## 安卓客户端

Flutter 源码位于 [`flutter_app/`](flutter_app/)，应用显示名与 profile 为 `dsh_remote` / DSH Remote。

```bash
cd flutter_app
flutter pub get
flutter build apk --release
```

产物位于 `flutter_app/build/app/outputs/flutter-apk/app-release.apk`。仓库不再附带历史 APK 与旧原生 Android 工程，请按当前 `flutter_app/` 源码构建安装包。

客户端已接入手机端会话、回答与审批、历史增量同步、通知、快捷方式、生物识别应用锁、分享链接、已上传文件、已安排任务和资料空间等功能。

## 仓库结构

| 路径 | 说明 |
|---|---|
| `lib/` | 电脑端 DSH 插件：HTTP / SSE、`/api/v1` 原生接口、配对与安全、会话与日程、分享、移魂等 |
| `client/` | DSH 设置页里的「遥控设置」客户端模块 |
| `flutter_app/` | Flutter 安卓客户端源码与测试 |
| `relay-server/` | 自建单租户中继部署脚本与说明 |
| `relay-multi/` | 自建多用户中继 |
| `scripts/` | 配对 CLI、测试、i18n 与维护脚本 |
| `test/` | Node.js 服务端离线测试 |

## 开发与验证

```bash
npm test
node client/verify.mjs
```

手机端测试与静态检查：

```bash
cd flutter_app
flutter analyze
flutter test
```

`npm test` 为离线测试，不要求 DSH 正在运行。发布前可运行 `npm pack --dry-run` 检查包内容。

## 安全说明

- 二维码和配对链接含一次性配对凭据，请勿公开或转发给不可信的人。
- 手机端与电脑端只应通过可信网络或你信任的中继连接。
- 「完全权限」会允许远端执行系统命令，请谨慎开启。
- 插件以当前用户权限运行，只安装可信来源的代码。

完整传输、存储与权限边界见 [DISCLOSURE](DISCLOSURE)。

## 许可

本项目采用 [MIT 许可证](LICENSE) 开源，保留上游开源作者的版权声明。