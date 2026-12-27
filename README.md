<p align="center">
  <a href="https://github.com/OlivOS-Team/OlivOS-Companion">
    <img src="resource/OlivOS_SIP.jpg" width="384" height="216" alt="OlivOS 青果核">
  </a>
</p>

<div align="center">

# OlivOS Companion

**OlivOS 托盘** · 多实例 WebUI 客户端与本地实例管理器<br>
**Witness Union / 见证联合**

<a href="https://github.com/OlivOS-Team/OlivOS-Companion/releases/latest">
  <img src="https://img.shields.io/github/v/release/OlivOS-Team/OlivOS-Companion?color=00A0EA" alt="Release">
</a>
<a href="https://github.com/OlivOS-Team/OlivOS-Companion/releases">
  <img src="https://img.shields.io/github/downloads/OlivOS-Team/OlivOS-Companion/total" alt="Downloads">
</a>
<a href="https://github.com/OlivOS-Team/OlivOS-Companion/blob/main/LICENSE">
  <img src="https://img.shields.io/badge/license-AGPL--3.0-blue" alt="License">
</a>
<a href="https://github.com/OlivOS-Team/OlivOS-Companion/actions/workflows/build.yml">
  <img src="https://github.com/OlivOS-Team/OlivOS-Companion/actions/workflows/build.yml/badge.svg" alt="Build">
</a>

<a href="#功能一览">功能一览</a>
·
<a href="#下载安装">下载安装</a>
·
<a href="#快速上手">快速上手</a>
·
<a href="#常见问题">常见问题</a>
·
<a href="#许可证">许可证</a>
·
<a href="docs/README.md">开发文档</a>

</div>

OlivOS Companion（中文名 **OlivOS 托盘**）是一个跨平台的 OlivOS 客户端。它既可以连接已经部署好的远端 OlivOS WebUI，也可以在电脑或 Android 完整版中直接创建并运行本地 OlivOS 实例，不用自己敲命令配置环境。

> 只想在手机上连接已有的 OlivOS？下载 **Android 远程版**即可；还想在手机上创建本地实例，请下载 **Android 完整版**。

## 功能一览

- **多实例管理**：保存多个 OlivOS 实例，点击卡片即可打开，随时切换；支持自动登录和明暗主题同步。
- **本地 OlivOS 实例**：Windows、macOS、Linux 与 Android 完整版可直接创建、启动、停止本地实例，支持版本切换、查看日志、重置登录凭证和打开实例目录。
  - 桌面端可选「源码运行」或「发布成品（CLI）运行」；Windows x64 与 Linux x64 的源码运行还可选 PyPy 7.3.23（实验性）运行时，其余平台与默认仍为 CPython；Android 完整版使用内置 Python 环境，同一时间运行一个本地实例，并支持后台保活。
- **导入与导出**：通过剪贴板、二维码图片或相机扫码添加实例；支持批量选择、排序，以及导出/导入本地实例运行数据包。
- **文件管理器**：在应用内浏览和管理 userdata 文件，支持上传、下载、图片与文本预览；桌面端可在系统文件管理器中打开当前目录。
- **下载与更新**：设置中可配置系统代理、PyPI 镜像和 GitHub 代理站（支持测速与失败自动回退）；右上角「更新」可检查并安装新版本。
- **桌面体验**：系统托盘、开机自启动、关闭到托盘/退出询问；多个窗口共享实例状态，不会重复启动。
- **界面语言**：简体中文、English、日本語、한국어、Deutsch、Français、Español、Italiano、Português、Русский、Esperanto，可跟随系统或手动切换。

## 下载安装

前往 [GitHub Releases](https://github.com/OlivOS-Team/OlivOS-Companion/releases) 下载。文件名中的 `<version>` 是版本号，例如 `v1.0.1` 对应 `1.0.1`。

| 平台 | 推荐下载 | 说明 |
| --- | --- | --- |
| Windows | `olivos-companion-<version>-windows-setup-x64.exe` | 安装版，自动创建快捷方式并检测/安装 VC++ 运行库；首次运行需要 WebView2 Runtime（Windows 11 通常自带） |
| Windows 便携版 | `olivos-companion-<version>-windows-portable-x64.zip` | 解压即用，数据保存在同目录；需自行准备 VC++ 运行库与 WebView2 Runtime |
| Android 完整版 | `olivos-companion-<version>-android-universal.apk` | 可创建本地实例；不确定手机架构就选 universal，也可选择 arm64-v8a / armeabi-v7a / x86_64 的 APK |
| Android 远程版 | `olivos-companion-remote-<version>-android-universal.apk` | 中文名「OlivOS 远程托盘」，只连接远程 WebUI，不含本地实例；可与完整版同时安装 |
| macOS | `olivos-companion-<version>-macos.zip` | 解压后运行 `.app` |
| iOS | `olivos-companion-<version>-ios.zip` | 未签名构建，需要自行签名安装；仅支持远程连接 |
| Linux（开发预览） | `olivos-companion_<version>_amd64.deb`、`olivos-companion-<version>-x86_64.AppImage`、`olivos-companion-<version>-linux-x64.tar.gz` | 面向 Debian 13；AppImage 已包含 WPE WebKit / GTK 运行库；暂按开发预览使用 |

小提示：

- Windows 安装包目前未签名，SmartScreen 可能提示；可在 Release 中对照同名 `.sha256` 文件校验。
- Android 覆盖安装若提示签名不一致，请先卸载旧版再装。
- 中文环境下应用名显示为「OlivOS 托盘」，英文为「OlivOS Companion」。

## 快速上手

### 方式一：连接已有的 OlivOS

1. 启动 OlivOS，确认它的 WebUI 可以在当前设备访问（例如 `http://192.168.1.10:20480`）。
2. 打开 Companion，点右上角「+」→「连接远程实例」，填写名称（可选）、WebUI 地址和密码；需要自动登录就打开「自动登录」。
3. 保存后点击实例卡片即可进入 WebUI，返回列表即可切换其他实例。
4. 已有配置也可通过剪贴板、二维码图片或手机扫码导入。

### 方式二：在本机创建 OlivOS 实例

> 支持 Windows / macOS / Linux 与 Android 完整版；iOS 和 Android 远程版不支持。

1. 点右上角「+」→「创建本地实例」。
2. 选择 OlivOS 版本（正式版或 beta 标签都可以）、填写实例名称（可选）和端口（可保持默认）。
3. 桌面端选择运行方式：
   - **源码**（默认）：自动准备 Python 环境和依赖；Windows x64 / Linux x64 可选择「Python 运行时」为 CPython（3.10～3.15）或 PyPy 7.3.23（实验性）；
   - **发布成品（CLI）**：直接下载官方打包好的 OlivOS 成品，无需额外准备 Python 环境。
   Android 完整版使用应用内置的 Python 环境。
4. 创建完成后点击启动按钮，等待就绪即可进入 WebUI。
5. 首次使用本地实例前，建议打开「设置 → 下载」，按网络情况选择 PyPI 镜像、GitHub 下载源或代理，下载会更快更稳。

常用操作都在本地实例卡片的更多菜单里：切换版本、重置登录凭证、打开实例目录、查看日志、导出运行数据等；桌面端源码模式还提供包管理。

### 导入导出与数据管理

- 右上角「更多」→「文件管理器」可管理 userdata 文件；桌面端还可用系统文件管理器打开当前目录。
- 本地实例菜单 →「导出运行数据」可备份实例数据；「+」菜单 →「从数据包导入」可在新设备恢复。
- 导出的配置或数据包可能包含账号、密码和插件配置等敏感信息，请妥善保管，不要发送给不可信的人。

## 常见问题

- **Android 上找不到「创建本地实例」？** 请确认安装的是 Android 完整版；Android 远程版和 iOS 只支持连接远程 WebUI。
- **为什么 Android 一次只能运行一个本地实例？** 这是开发时出于后台保活与稳定性考虑做出的取舍——多实例同时运行保活较困难；可以保存多个实例，但同一时间只运行一个，切换时会提示先停止当前实例。后续如果用户需求较多，会评估支持同时运行多个本地实例。
- **本地实例下载很慢或失败？** 进入「设置 → 下载」，尝试切换 PyPI 镜像、GitHub 下载源或代理模式，也可以点「测速」选择最快线路。
- **PyPy 运行时是什么？有什么限制？** Windows x64 / Linux x64 的源码实例可在创建或切换版本时选择「Python 运行时 → PyPy 7.3.23（实验性）」（系统 Python 路径不受版本限制）；`extend` 插件生态依赖全部支持，但 PyPy 下不提供 COM/GUI 功能（`win32com`/`pythoncom` 为兼容占位）、不安装 `grpcio`/`grpcio-tools`，依赖额外二进制包的插件可能不兼容；旧 OlivOS 版本若不支持会直接报错，请使用包含 PyPy 依赖规则的版本。
- **Windows 提示不安全或安装被拦截？** 安装包目前未签名，请确认从官方 Releases 下载，并用 `.sha256` 文件核对。
- **Linux 可以日常使用吗？** 目前为开发预览，首次使用前请阅读 [Linux 开发预览](docs/linux.md)；反馈问题时请尽量附上日志。
- **数据保存在哪里？** Windows 安装版的数据在 `%APPDATA%\com.olivosteam\olivos_companion`，本地实例默认在安装目录的 `userdata\olivos`；Windows 便携版的数据在 exe 同目录的 `userdata`。其他平台和完整说明见 [数据与运行目录](docs/data-layout.md)。
- **自动登录密码安全吗？** 密码保存在系统安全存储中；Windows 使用 DPAPI 并绑定当前用户。

## 许可证

本项目以 [GNU Affero General Public License v3（AGPL-3.0）](LICENSE) 发布。

- 应用内「关于 → 版本」可查看 Dart/Flutter 组件版本与许可证；关于页可直接打开 AGPL-3.0 与第三方组件声明的中英双语对照文本。
- Android Python/Chaquopy、Linux WPE WebKit、Windows VC++ 运行库等原生与运行期第三方组件声明见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)（中英双语）。
- 应用内 AGPL-3.0 与 Windows 安装器中文界面使用开放原子开源基金会「源译识」项目整理的中英双语参考译文（非官方译文，以 [英文原文](https://www.gnu.org/licenses/agpl-3.0.en.html) 为准）。

## 开发文档

开发、构建、签名和调试说明见 [docs/README.md](docs/README.md)：

- [开发环境与磁盘约定](docs/dev-environment.md)
- [CI 与构建](docs/ci.md)
- [Linux 开发预览](docs/linux.md)
- [Visual Studio 调试](docs/visual-studio.md)
- [数据与运行目录](docs/data-layout.md)

## 声明

OlivOS 名称、图标及相关品牌归 OlivOS 项目及其贡献者所有。OlivOS 本体以 AGPL-3.0 许可发布，由本应用下载的 OlivOS 源码遵循其自身许可证。

> 世界是属于每一个人的。要创造一个充满逻辑并尊重每一个人的世界。
>
> ——А. Бабуров, А. Гутнов, И. Лежава и др.《Новый элемент расселения: на пути к новому городу》. Москва: Стройиздат, A.D. 1966.
