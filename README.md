# DSH DroidLink

把电脑上的 [DeepSeek Harness（DSH）](https://github.com/deepseek-ai/DeepSeek-Harness) 接到安卓手机上：随时看进度、回问题、接着对话、完成通知。

由 DSH Everywhere 的 Flutter 客户端独立发行而来，兼容原有后端，并增强了安全性及原生接口支持。

| 组成 | 装在哪 | 是什么 |
| --- | --- | --- |
| DSH 插件 `dsh-droidlink` | 电脑上的 DSH | 起手机服务、出配对二维码、把会话事件推到手机 |
| 安卓 App（APK） | Android 手机 | 遥控端：看进度、回问题、审批、继续对话 |

## 电脑端：npm 安装

需要 Node.js 22+ 和 DeepSeek Harness（DSH）。

```bash
dsh plugin --profile web add dsh-droidlink
```

如果当前 npm 源还没有这个包，可以直接从 GitHub 安装：

```bash
dsh plugin --profile web add github:KK-SUPERstar/dsh-droidlink
```

安装后重启 DSH，打开「设置 → 遥控设置」，看到连接地址和二维码即可。

## 手机端：APK 介绍

从 [Releases](https://github.com/KK-SUPERstar/dsh-droidlink/releases/latest) 下载最新 APK（目前为 `DSH-DroidLink-0.3.17.apk`），安装到 Android 手机。

| 项目 | 说明 |
| --- | --- |
| 应用名 | DSH DroidLink |
| 系统要求 | Android 9 及以上，arm64 |
| 安装包大小 | 约 70 MB |
| 什么做的 | 独立 Flutter 客户端（源码在 `flutter_app/`），不是网页壳 |

**能做什么**

- **会话**：看电脑上 DSH 的会话进度和已完成用时，接着对话；支持新建会话、切换或登记工作区（电脑上的目录）、分叉会话。
- **回到问题与审批**：DSH 停下来向你提问或请求审批时，直接在手机上回答。
- **模型与用量**：切换当前会话的模型、调深度思考档位；看上下文占用和各模型 token 用量。
- **文件与资料**：发送图片和文件，看已上传文件、「资料空间」、项目列表。
- **更多**：已安排任务（定时任务）、限时只读分享链接、插件列表、Code。
- **安全**：配对后使用设备凭据访问；可以给整个 App 开应用锁、给会话加本地锁（生物识别解锁），支持桌面快捷方式。

**申请了哪些权限**

| 权限 | 用途 |
| --- | --- |
| 相机 | 扫「遥控设置」里的配对二维码 |
| 通知 | 完成提醒、提问与审批提醒 |
| 生物识别 | 应用锁、会话本地锁 |
| 震动 | 完成与提醒的触感反馈 |
| 网络 | 连接电脑上的 DroidLink 服务 |

**安装**：下载 APK 后用系统安装器打开（首次需允许「安装未知来源应用」）。

需要自行构建时：

```bash
cd flutter_app
flutter pub get
flutter build apk --release
```

> 仓库 `main` 的客户端源码版本为 0.3.19+23（公网配对地址强制 HTTPS、中继证书信任锚），比 Releases 里的 0.3.17 新，要等下一次发 APK 才带上。

## 配网（扫码前先确认）

**扫码只完成设备授权，不会自动解决网络连通问题。** 如果手机访问不到电脑的地址，扫码后同样会连接失败。先按你的使用场景选一种方式：

| 场景 | 怎么配网 |
| --- | --- |
| 手机和电脑在同一个 Wi-Fi | 手机连上同一个 Wi-Fi，在「设置 → 遥控设置」里用局域网地址的二维码配对。注意公司/公共 Wi-Fi 可能开启 AP 隔离，导致设备互访不了。 |
| 出门也要用，能装 App | 电脑和手机都安装 Tailscale，并登录同一个账号；回到「遥控设置」刷新地址，选 Tailscale 地址的二维码配对。 |
| 不想装 Tailscale | 在「遥控设置」开启公网访问 / Cloudflare 隧道，等 `https://...` 公网地址出现后，用公网地址的二维码配对（首次可能需要下载隧道组件）。 |
| 有自己的服务器或域名 | 按 `relay-server/` 或 `relay-multi/` 部署中继，把中继地址填到「遥控设置」，再用该地址的二维码配对。 |

配好后先确认手机能访问电脑显示的地址；打不开就是网络还没通，重扫二维码没有用。另外检查电脑防火墙是否放行 DSH 端口（默认 `3090`）。

## App 使用

1. 先在电脑上启动 DSH 和 DroidLink 插件，按上面的「配网」选好手机能访问的地址。
2. 手机打开 App，扫描「设置 → 遥控设置」里的二维码，完成设备授权。
3. 授权成功后，在手机上查看会话进度、回复提问、处理审批、继续对话。
4. 在「更多」页可以开启应用锁和桌面快捷方式，或进入已安排、分享、插件等入口。

## 这一版做了哪些工作

### 服务端 0.2.2（2026-12-28，已发布到 npm）

按第三方渗透测试报告完成安全加固。**只影响服务端和手机网页，不用重装 App，但电脑上的 DSH 要重启一次才生效。**

| 级别 | 问题 | 修复 |
| --- | --- | --- |
| 高 | 目录浏览没有边界：配对过的设备能列出电脑上任意目录 | 浏览和新建文件夹限制在「用户主目录 + 已登记的工作区」，越界返回 403；要放开别的盘，在设置里写 `browseRoots`（一行一个）或设环境变量 `DSH_DROIDLINK_BROWSE_ROOTS` |
| 中 | 文件读取只卡扩展名：`.md`、`.log`、`.json` 这类白名单类型全盘可读 | 扩展名白名单 + 路径范围两道闸门一起过；插件自己要发的图片和附件不受影响 |
| 中 | 配对码可重放：30 分钟内任何来源都能兑，每兑一次发一张新的设备凭据 | 配对码只认第一次兑换的来源（IP + 浏览器标识）；同一台设备刷新、重试照常可用且始终拿到同一张凭据，别的来源拒绝并记审计日志 |
| 低 | 缺少安全响应头 | 统一加 `X-Content-Type-Options: nosniff`、`X-Frame-Options: SAMEORIGIN`、`Referrer-Policy: no-referrer`，HTTPS 下再加 HSTS |

另外两处顺带改动：配对码「已过期」和「电脑上没有这枚码」现在能分清；口令试错限速本来就有（同一来源连错 5 次，第 6 次起 429 并封一分钟），本次没改。

完整条目见 [CHANGELOG.md](CHANGELOG.md)。

### 安卓客户端 0.3.19+23（源码已合入 `main`，待随下一次 APK 发布）

- 公网配对地址强制 HTTPS：`http` 只允许 `localhost`、回环和内网地址，公网地址给 `http` 一律判为无效。
- 新增中继证书信任锚（`flutter_app/lib/relay_tls.dart`），接自签证书的中继不用再关校验。
- Android 清单保留明文流量开关，只服务局域网 `http` 直连。

## 界面截图

| 首页 | 会话列表 | 更多功能 |
| :---: | :---: | :---: |
| <img src="screenshots/home.jpg" width="240"> | <img src="screenshots/drawer.jpg" width="240"> | <img src="screenshots/more.jpg" width="240"> |
| 聊天 | 聊天菜单 | 搜索与功能 |
| <img src="screenshots/chat.jpg" width="240"> | <img src="screenshots/chat-menu.jpg" width="240"> | <img src="screenshots/search.jpg" width="240"> |

## 许可

本项目基于 DSH Everywhere（MIT License）开发，沿用 MIT 协议并保留原作者版权声明，详见 [LICENSE](LICENSE)。