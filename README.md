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

## App 使用

1. 先在电脑上启动 DSH 和 DroidLink 插件。
2. 手机打开 App，扫描「设置 → 遥控设置」里的二维码完成配对。
3. 配对后，在手机上查看会话进度、回复提问、处理审批、继续对话。
4. 在「更多」页可以开启应用锁和桌面快捷方式。

## 界面截图

| 首页 | 会话列表 | 更多功能 |
| :---: | :---: | :---: |
| <img src="screenshots/home.jpg" width="240"> | <img src="screenshots/drawer.jpg" width="240"> | <img src="screenshots/more.jpg" width="240"> |
| 聊天 | 聊天菜单 | 搜索与功能 |
| <img src="screenshots/chat.jpg" width="240"> | <img src="screenshots/chat-menu.jpg" width="240"> | <img src="screenshots/search.jpg" width="240"> |

## 许可

本项目基于 DSH Everywhere（MIT License）开发，沿用 MIT 协议并保留原作者版权声明，详见 [LICENSE](LICENSE)。