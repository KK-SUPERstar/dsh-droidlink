# 更新日志

本文件记录 DSH DroidLink 的版本变更。

## [0.2.1] - 2026-12-27

- 「遥控设置」页面顶部新增下载安卓 App（APK）的链接，指向 GitHub 最新 Release，npm 用户不用再自行翻仓库找安装包。

## [0.2.0] - 2026-12-27

DSH DroidLink 自有仓库整理版。

### 变更

- npm 包名改为 `dsh-droidlink`，命令行工具改为 `dsh-droidlink-pair`，插件与设置页标识统一为 DSH DroidLink。
- README、安装说明和仓库地址全部改为 `github.com/KK-SUPERstar/dsh-droidlink`，不再沿用上游安装地址。
- 移除旧原生 Android 工程（`android/`）、历史 APK（`dist/`）、旧文档与任务记录（`docs/`、`tasks/`）以及上游历史资料。
- 移除仅服务于旧 Android 工程的测试与发布脚本，保留当前服务端与 Flutter 客户端的测试。
- 服务端合并本地优先性能改造、`/api/v1` 原生快照/增量历史/日程/分享路由与安全加固。
- Flutter 安卓客户端加入会话与项目、审批与回答、已上传文件、已安排任务、资料空间、分享、应用锁与桌面快捷方式等功能。

### 说明

- 本版本已发布到 npm 官方源。
- 安卓客户端源码位于 `flutter_app/`，请按当前源码构建 APK。