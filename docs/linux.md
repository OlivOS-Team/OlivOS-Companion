# Linux 开发预览

Linux 目前是**开发预览**，已进入主构建和 Release 流程，但尚未完成真机验收。当前提供 `.deb`、AppImage 和通用 tar.gz；Flatpak/Snap 暂缓。

## 环境要求

- Flutter 3.50.1
- Debian 13（trixie）x86_64
- GTK 3、WPE WebKit 2.x、WPEBackend-FDO

Ubuntu 22.04 自带的 WPE WebKit 2.36 缺少插件使用的 `WebKitNetworkSession` 等 API，无法构建；Ubuntu 24.04 已移除 WPE 包。CI 使用 `debian:trixie` 容器完成构建。

安装构建依赖：

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  build-essential clang cmake ninja-build pkg-config git \
  libgtk-3-dev liblzma-dev libglib2.0-dev \
  libsecret-1-dev libwayland-dev libepoxy-dev \
  libwpe-1.0-dev libwpewebkit-2.0-dev \
  libwpebackend-fdo-1.0-dev libsoup-3.0-dev
```

`flutter_inappwebview_linux` 的 CMake 还会在构建时下载 `nlohmann/json`，首次构建需要网络。

## 构建与运行

```bash
flutter pub get
flutter build linux --release
./build/linux/x64/release/bundle/olivos_companion
```

生成 `.deb` 和 AppImage：

```bash
PACKAGE_VERSION=0.2.5 ./tools/package_linux.sh
```

脚本输出到 `dist/`。`.deb` 安装到 `/opt/olivos-companion`，并提供 `/usr/bin/olivos-companion`、桌面文件和图标，使用系统 WPE WebKit；AppImage 打包 Debian 13 的 WPE WebKit 2.48、辅助进程和 injected bundle，并在启动时把辅助进程路径映射到 bundle 内。`.deb` 与 AppImage 的 `/usr/share/doc/olivos-companion/` 中附带 `THIRD_PARTY_NOTICES.txt`，AppImage 根目录也提供该文件，并尽量收集内嵌 WPE/GTK 等库的 Debian copyright 文件到 `third-party/`。

CI 中由主 `.github/workflows/build.yml` 的 `build-linux` 任务在 Debian 13 容器内构建；Release 阶段生成 `olivos-companion-<version>-linux-x64.tar.gz`（bundle 根目录包含 `THIRD_PARTY_NOTICES.txt`），并附带 `linux-deb` 和 `linux-appimage` 中的 `.deb` 与 AppImage。

## 当前能力

- 实例列表、添加/编辑/删除、配置导入导出
- 打开 WebUI、自动登录、Cookie/localStorage 持久化
- 主题同步、退出登录桥接
- 二维码导出与图片导入（桌面保存对话框）
- 彩蛋诊断中的 `HZ`：通过 `GdkMonitor` 读取窗口所在显示器刷新率
- 安全存储：依赖 libsecret 和系统 Secret Service（GNOME Keyring / KWallet）

## 已知限制

- WPE WebView 仍为 beta；DMA-BUF 纹理路径需要在目标显卡和 Wayland/X11 环境实测。
- 未实现 Linux 原生标题栏着色；开屏动画期间标题栏不会跟随品牌蓝。
- 相机扫码在 Linux 不显示（`mobile_scanner` 无 Linux 实现）；二维码图片导入可用。
- `.deb` 依赖 Debian 13 的 WPE WebKit 2.48 / GTK 运行库；AppImage 自带 WPE WebKit 2.48 和主要共享库，通过启动脚本适配非 Debian 的目录布局。
- 只提供 `.deb`、AppImage 和可执行 bundle，没有自动更新或软件源集成。

## 验证状态

CI 构建已通过：Debian 13（trixie）、WPE WebKit 2.48、WPEBackend-FDO，产出 `olivos-companion-linux-x64.tar.gz`。尚未完成 Linux 真机 WebUI 验收；验收前请按上面的环境要求、能力列表和已知限制逐项验证。
