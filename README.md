# PrismX

基于 **Flutter (`prism_ui`) + Rust (`flutter_rust_bridge` v2) + Kotlin 前台服务** 的轻量级安卓 X（Twitter）视频 / GIF / 图片下载器。

## 核心特性

- **无感分享下载**：在 X 中点击「分享 → 更多分享 → **PrismX**」，透明 `ShareReceiverActivity`（不进入多任务列表）秒接链接并立刻返回 X，不打断浏览；后台由 `DownloadForegroundService` (`dataSync`) 驱动 Rust 核心引擎下载并实时更新通知进度。
- **纯原生后台引擎**：通过 `android_jni.rs`（`jni` crate）让 Kotlin Service 直接调用同一个 Rust 核心单例 (`AppCore`) 与 SQLite 数据库，**冷启动后台下载无需拉起 Flutter UI 树**。
- **五层多源解析回退**：FxTwitter API → VxTwitter API → X GraphQL → Syndication API → HTML Meta，自动提取视频（MP4 最高码率 / 720p / 480p）、GIF（MP4）及多图原图（`name=orig`）。
- **网络与隐私保护**：默认跟随手机系统 VPN / 代理，可选 **HTTP / SOCKS5 代理地址**；可选 **X Cookie** 仅用于请求 `x.com` GraphQL（用于登录/NSFW 可见推文），不会发送给任何第三方解析源。
- **可选存储位置与去重**：支持预设目录（`Movies/PrismX`、`Pictures/PrismX`、`DCIM/PrismX`、`Download/PrismX`）及 Android SAF 自定义文件夹；命名格式 `@作者_推文ID_序号.ext`；已下载推文自动跳过并通知提醒。
- **队列与重试**：最大并发数（默认 3）、指数退避自动重试（默认 2 次）；支持取消排队/重试中任务；失败通知带「重试」按钮，进度通知带「取消」按钮，完成通知点击直接打开文件。
- **prism_ui 液态玻璃界面**：
  - 3 Tab `NavigationDock`（任务 / 历史 / 设置），平移切换、弹性回弹与震动反馈，支持 `简洁 / 标准 / 极致` 动画效果分级及深浅色模式。
  - **实时折射液态玻璃内置播放器**：自定义 Impeller 运行时着色器（`shaders/live_liquid_glass.frag`）直接对底层视频画面进行边缘折射、色散（极致档）与柔和磨砂（标准档），无离屏 `OpacityLayer` 断层淡入淡出、原地弹性按压与不泛白边的局部内高光。
  - 支持双指缩放（`1.0×`–`4.0×`）与双击放大/还原、一键横竖屏切换、高辨识度红色斜杠静音图标。

## 目录结构

```text
prismx/
├── rust/
│   ├── Cargo.toml
│   └── src/
│       ├── core/
│       │   ├── models.rs          # 任务、设置、解析结果与事件模型
│       │   ├── db.rs              # SQLite (bundled) 持久化与去重
│       │   ├── parser.rs          # 链接提取、t.co 跳转与五层多源解析回退链
│       │   └── downloader.rs      # AppCore 单例、并发信号量、重试与流式下载
│       ├── android_jni.rs         # Kotlin <-> Rust JNI 桥接
│       └── api/prismx_api.rs      # flutter_rust_bridge 导出接口
├── shaders/
│   └── live_liquid_glass.frag     # 实时视频液态玻璃折射着色器
├── android/app/src/main/
│   ├── AndroidManifest.xml
│   ├── res/xml/file_paths.xml     # FileProvider 路径配置
│   └── kotlin/com/prismx/app/
│       ├── NativeBridge.kt        # librust_lib_prismx.so 加载与回调接口
│       ├── ShareReceiverActivity.kt
│       ├── DownloadForegroundService.kt
│       ├── MediaStoreHelper.kt    # MediaStore / SAF 文件管理
│       └── MainActivity.kt
└── lib/
    ├── main.dart                  # PrismApp + NavigationDock 主壳
    ├── l10n.dart                  # 中文 UiLocalizations 实现
    ├── icons.dart                 # prism_ui Glyph 线性图标集
    ├── widgets/prism_page_bar.dart
    ├── state/app_controller.dart
    ├── utils/formatters.dart
    └── pages/
        ├── tasks_page.dart        # 粘贴栏、剪贴板提示、下载队列
        ├── history_page.dart      # 历史列表、缩略图、操作菜单
        ├── video_player_page.dart # 实时液态玻璃视频播放器
        └── settings_page.dart     # 画质、存储、并发、重试、代理、Cookie、外观与动画分级
```

## 常用命令

```powershell
# 重新生成 Rust <-> Dart 绑定（修改 rust/src/api/ 后执行）
flutter_rust_bridge_codegen generate

# 静态分析
flutter analyze lib

# 真机调试运行（仅 64 位 ARM 真机）
flutter run --target-platform android-arm64

# 打包 Release APK
flutter build apk --release --target-platform android-arm64
```

输出 APK 位置：`build/app/outputs/flutter-apk/app-release.apk`。

## 下载与使用提示

1. 前往 [Releases](https://github.com/zhao242800-alt/prismx/releases) 下载 `PrismX-v1.0.0-arm64-v8a.apk` 安装（目前仅构建 `arm64-v8a` 架构，使用 debug 密钥签名）。
2. 首次打开 App 请允许 **通知权限**（Android 13+），否则后台下载进度和完成提醒不会显示。
3. 如手机使用 Clash / V2Ray 等 VPN，默认无需额外配置即可直连；如需指定代理端口，可在「设置 → 代理地址」填写（如 `http://127.0.0.1:7890` 或 `socks5://127.0.0.1:7890`）。
4. 遇到需要登录/NSFW 的推文，可在「设置 → X Cookie」填写 `auth_token=...; ct0=...`（仅发往 `x.com`）。
5. 请仅用于合法合规的个人学习与备份用途，并遵守 X 平台条款与内容版权规定。
