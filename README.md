# DSH DroidLink

基于 DSH Everywhere 的独立 Flutter 客户端发行版，兼容原有后端，并增强了安全性及原生接口支持。

把电脑上的 [DeepSeek Harness（DSH）](https://github.com/deepseek-ai/DeepSeek-Harness) 接到安卓手机上：随时看进度、回问题、接着对话、完成通知。

## npm 安装

需要 Node.js 22+ 和 DeepSeek Harness（DSH）。

```bash
dsh plugin --profile web add dsh-droidlink
```

如果当前 npm 源还没有这个包，可以直接从 GitHub 安装：

```bash
dsh plugin --profile web add github:KK-SUPERstar/dsh-droidlink
```

安装后重启 DSH，打开「设置 → 遥控设置」，看到连接地址和二维码即可。

## 安装 App

从 [Releases](https://github.com/KK-SUPERstar/dsh-droidlink/releases/latest) 下载 APK，安装到 Android 手机（Android 9 及以上，arm64）。

需要自行构建时：

```bash
cd flutter_app
flutter pub get
flutter build apk --release
```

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
4. 在「更多」页可以开启应用锁和桌面快捷方式。

## 界面截图

| 首页 | 会话列表 | 更多功能 |
| :---: | :---: | :---: |
| <img src="screenshots/home.jpg" width="240"> | <img src="screenshots/drawer.jpg" width="240"> | <img src="screenshots/more.jpg" width="240"> |
| 聊天 | 聊天菜单 | 搜索与功能 |
| <img src="screenshots/chat.jpg" width="240"> | <img src="screenshots/chat-menu.jpg" width="240"> | <img src="screenshots/search.jpg" width="240"> |

## 许可

本项目基于 DSH Everywhere（MIT License）开发，沿用 MIT 协议并保留原作者版权声明，详见 [LICENSE](LICENSE)。