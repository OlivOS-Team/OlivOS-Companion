<p align="center">
  <a href="https://github.com/OlivOS-Team/OlivOS-Companion">
    <img src="resource/OlivOS_SIP.jpg" width="384" height="216" alt="OlivOS 青果核">
  </a>
</p>

<div align="center">

# OlivOS Companion

**OlivOS 多实例 WebUI 客户端与本地实例管理器**<br>
中文名称：**OlivOS 托盘**<br>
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

<a href="#功能">功能</a>
·
<a href="#下载">下载</a>
·
<a href="#开始使用">开始使用</a>
·
<a href="docs/README.md">开发文档</a>
·
<a href="#许可证">许可证</a>

</div>

OlivOS Companion 是一个跨平台的 OlivOS WebUI 客户端与本地实例管理器，用桌面或移动设备快速进入、切换甚至在本机搭建多个 OlivOS 实例。它不修改 OlivOS 源代码：既可以连接已经部署好的远端 OlivOS WebUI，也可以在桌面三平台和 Android 完整版中拉取 OlivOS 官方 tag 源码并在本机运行，桌面端还可直接下载官方 Release CLI 成品启动。Android 远程版（OlivOS Companion Remote / OlivOS 远程托盘）不包含 OlivOS 本体，仅保留远端 WebUI 客户端功能，并使用独立应用 ID 与完整版共存。

## 功能

- **多实例管理**：为每个 OlivOS 实例保存名称、WebUI 地址和登录信息，在列表中快速切换。
- **本地 OlivOS 实例**（桌面三平台与 Android 完整版）：
  - 创建时从 GitHub 仅下载选定 tag 的源码归档，并用 GitHub 树 SHA 逐文件校验内容；创建与切换版本时列表同时包含正式版与 beta（预发布）tag，可直接选择；设置中的 stable / beta 渠道仅决定默认推荐和自动检查更新的优先项（没有正式 tag 时会回退到最新 beta tag）。
  - 桌面端每个实例使用独立 venv，默认自动下载 python-build-standalone 的 Python 3.11（可在 3.10～3.15 中选择或使用系统 Python，创建与切换版本时均可选择，不再使用 uv 的托管 Python 版本链接/junction）；Android 完整版使用 Chaquopy 内置 Python 3.10 与固定依赖环境。
  - 桌面三平台支持「发布成品（CLI）」运行方式：从所选 tag 的 GitHub Release 下载官方 CLI PyInstaller 成品（仅走 GitHub API、Release 下载地址及现有代理站，不访问 OlivOS 官方更新源），校验 SHA-256 与大小后解压到实例目录启动，无需源码、uv 或 Python 环境；已有实例可在“切换版本”弹窗中原地切换运行方式与版本。发布成品实例不显示包管理入口，其 WebUI 配置会关闭自动更新检查，且在应用内嵌 WebView 中 OlivOS 的更新按钮显示为不可用；但直接用外部浏览器打开 WebUI 时该入口仍可能存在。
  - 实例配置只持久化 `conf/config.json` 覆盖项，建立新实例时不再生成 `conf/basic.json`，每次启动使用当前所选 OlivOS 版本的内置默认配置（WebUI 端口/地址与语言通过启动环境传递）；已有实例目录中的 `conf/basic.json` 会原样保留并由 OlivOS 读取，不再自动生成、修改或迁移。
  - 支持实例启动、停止、状态显示、日志查看、版本切换与系统托盘；桌面端多个窗口通过同一个本地实例管理服务共享状态，不会重复启动同一实例。准备中/启动中也可从菜单停止并二次确认，带部署进度的长任务（创建、导入、切换版本、启动部署、重建环境、导出运行数据）均可取消；桌面端多个窗口共享的 `cancelOperation` / `stopInstance` 支持中断进行中的启动或部署。
  - 本地实例的更多菜单提供「管理实例」二级子菜单（包管理（桌面源码模式）、重置登录凭证、打开实例目录、导出运行数据、查看日志）。重置登录凭证会先确认新密码（默认随机、可自定义与校验），运行中实例在确认密码后弹停止确认并自动重启；打开实例目录会用内置文件管理器直达实例目录。
  - Android 完整版同一时间仅运行一个本地实例，启动另一个实例时会确认后停止当前实例再启动目标；UI 进程重建后可恢复运行中的实例状态。Android 完整版支持后台保活（前台服务、WakeLock、网络保持、看门狗、开机恢复、三项系统状态检测与跳转、通知权限与保活引导弹窗）；本地实例目录固定在应用私有默认位置，不可在设置或创建/导入时修改（旧目录覆盖与已有实例保持不变）。
  - 桌面端源码模式提供包管理：查看包列表、安装/卸载/升级、换源、重建环境、导出 requirements 和查看 venv 占用。
  - 支持将单个本地实例的核心运行数据导出为 `.zip` 数据包（`conf` 排除认证文件、`plugin/app|conf|data` 排除缓存/临时文件、`data` 排除 `webui/listen.json`；不包含 `lib/`、`logfile/`、源码、venv 与发布成品可执行文件）。导入数据包可建立新的本地实例：校验清单与路径安全、要求目标目录为空、自动生成新密码并重置 WebUI 认证，同时立即下载校验所选运行方式的源码快照或 Release CLI 成品；失败会回滚清理，不留下半成品实例。
  - 提供 userdata 文件管理器（桌面三平台与 Android 完整版，入口在右上角更多菜单）：浏览、新建文件夹、重命名、删除、上传多个文件（支持同名冲突的覆盖/自动重命名/跳过）、下载文件与文件夹打包下载；图片与文本支持应用内实时预览（缩放、复制、刷新），音频与视频调用系统默认播放器打开（不引入额外播放器依赖）。Windows 管理整个 `userdata/`，其他平台管理应用数据根目录；桌面三平台顶部栏支持在系统文件管理器中打开当前目录；应用关键文件只读保护，运行中实例占用的路径会阻止修改。
- **下载设置**：设置菜单 →「下载」，分为「代理设置」「Python 相关下载」「GitHub 相关下载」三块（Android 远程版与 iOS 无本地 Python 环境，仅显示代理设置与 GitHub 相关下载）。可配置代理模式（跟随系统/直连/指定 HTTP/HTTPS 代理）与绕过地址；PyPI 镜像站（内置 TUNA/Aliyun/Tencent/USTC 与自定义）；GitHub API、应用更新与版本归档共用下载源，支持代理站增删、启用、测速并选用最快站点，以及失败自动回退。本地实例设置保留目录与 OlivOS 更新两组。
- **应用更新**：右上角更多菜单 →「更新」可查看当前版本、远端最新版本、更新说明并切换正式版（默认）或测试版渠道；更新渠道独立于本地实例的 OlivOS 更新渠道。每次启动会在后台静默检查新版本（可在通用设置中关闭），有新版本时仅在更多图标显示角标，不自动弹窗。检查与下载复用下载设置中的代理与 GitHub 路由，并校验资产大小与 SHA-256。各平台策略：Windows 便携版询问后通过外部浏览器打开对应 Release 页面；Windows 安装版下载并校验官方安装包后打开交互式安装向导（不自行关闭应用或本地实例）；Android 完整版与远程版各自使用本 App 的下载设置下载本 App 前缀的 ABI APK（本 App universal 回退），校验后通过系统安装器确认安装，两者互不混用；macOS、Linux、iOS 仅检查提示并提供「前往 Releases」外链。
- **桌面集成**：系统托盘菜单可显示/隐藏主窗口、退出及启停本地实例；支持开机自启动。同时打开多个 Companion 窗口时只显示一个共享托盘图标（由最先启动的窗口持有，该窗口退出后自动交接给其它窗口）。多窗口时关闭任一窗口只会关闭该窗口，只要托盘仍在运行就不会停止本地实例；关闭最后一个窗口时可在通用设置中配置是否询问，以及不询问时选择退出 OlivOS（停止本地实例并关闭托盘）或最小化到托盘（本地实例继续在后台运行），询问时也可勾选“下次不再询问”记住本次选择；右键点击托盘图标选择“退出”会直接停止本地实例并退出所有窗口。
- **界面语言**：内置简体中文与 English，可跟随系统或手动切换。
- **接近原生的 WebUI 体验**：在应用内直接打开 OlivOS WebUI，并显示已读取到的 OlivOS 版本。
- **主题同步**：应用与 WebUI 内切换亮/暗模式时，标题栏、状态栏和 WebUI 主题保持一致。
- **配置导入导出**：支持从剪贴板、二维码图片或相机扫码导入实例；可导出全部或选定实例，也支持批量选择。
- **自动登录**：可将 WebUI 密码保存到系统安全存储，启动实例时自动登录。

## 下载

从 [GitHub Releases](https://github.com/OlivOS-Team/OlivOS-Companion/releases) 下载对应平台产物。

| 平台 | 产物 | 说明 |
| --- | --- | --- |
| Windows（推荐） | `olivos-companion-<version>-windows-setup-x64.exe` | 安装版，安装到 `Program Files`，创建开始菜单快捷方式，并检测/安装 VC++ 运行库。 |
| Windows | `olivos-companion-<version>-windows-portable-x64.zip` | 便携版，解压即用；目标机器仍需 VC++ 2015-2022 x64 和 WebView2 Runtime。 |
| Android（完整版） | `olivos-companion-<version>-android-universal.apk`、`...-android-arm64-v8a.apk`、`...-android-armeabi-v7a.apk`、`...-android-x86_64.apk` | 包含本地 OlivOS 实例能力；`universal` 兼容多架构，按 ABI 拆分的 APK 体积更小。支持覆盖升级；签名说明见开发文档。 |
| Android 远程版 | `olivos-companion-remote-<version>-android-universal.apk`、`...-android-arm64-v8a.apk`、`...-android-armeabi-v7a.apk`、`...-android-x86_64.apk` | 应用名 OlivOS Companion Remote（中文「OlivOS 远程托盘」），图标左下角带远程标识；不包含 OlivOS 本体，仅保留远端 WebUI 客户端功能；使用独立应用 ID（`com.olivosteam.olivos_companion.remote`），可与完整版同时安装；与完整版共用现有发布签名，无需新增签名配置。 |
| macOS | `olivos-companion-<version>-macos.zip` | 解压后运行 `.app`。 |
| iOS | `olivos-companion-<version>-ios.zip` | 未签名构建，需要自行签名安装。 |
| Linux（开发预览） | `olivos-companion_<version>_amd64.deb`、`olivos-companion-<version>-x86_64.AppImage`、`olivos-companion-<version>-linux-x64.tar.gz` | `.deb` 面向 Debian 13；AppImage 已包含 WPE WebKit/GTK 运行库；尚未完成真机验收。 |

Linux 目前为开发预览，已提供 `.deb`、AppImage 和通用 tar.gz；Flatpak/Snap 暂缓。真机 WebUI 验收完成前请谨慎用于生产环境，细节见 [Linux 开发预览](docs/linux.md)。

- `<version>` 为 Release tag 去掉 `v` 前缀后的版本号，例如 `v0.2.0` 对应 `0.2.0`。

- Windows 安装器支持简体中文和 English，并显示对应语言的 AGPLv3 文本。
- 安装器、窗口标题和桌面/应用列表名称会跟随系统语言：中文显示为「OlivOS 托盘」，英文显示为「OlivOS Companion」。
- Windows 安装包目前未签名，SmartScreen 可能提示；可在 Releases 中核对每个产物旁的 `.sha256` 文件。
- Android 如果覆盖安装时提示签名不一致，请先卸载旧版一次；签名与发布细节见 [CI 与构建](docs/ci.md)。

## 开始使用

### 连接远端 OlivOS

1. 启动 OlivOS，并确认它的 WebUI 可以在当前设备访问，例如 `http://192.168.1.10:20480`。
2. 打开 OlivOS Companion，点击右上角“添加”，填写实例名称（可选）、WebUI 地址和密码；需要自动登录时打开“自动登录”。
3. 保存后点击实例卡片即可进入 WebUI；返回实例列表即可切换到其他实例。
4. 已有配置可以通过剪贴板导入，也可以导入二维码图片，或使用移动端相机扫码。

### 在本机创建 OlivOS 实例

1. 在实例列表右上角“添加”菜单中选择“创建本地实例”（桌面三平台与 Android 完整版可用；Android 远程版不显示该入口，iOS 不支持）。
2. 选择版本 tag（默认 stable 渠道；上游目前只有预发布 tag 时可选择 1.0.8-beta.10 等版本）、填写名称与可选端口。
3. 桌面端可在“运行方式”中选择“源码”（默认，自动下载 uv 与托管 Python 3.11 并创建独立 venv 安装依赖，也可改用其它托管版本或本机已安装的 Python）或“发布成品（CLI）”（直接下载所选 tag 的官方 CLI Release 成品并校验）；Android 完整版可选择任意 OlivOS 版本 tag，但使用应用内置的 Python 依赖环境（若所选版本需要未内置的依赖，会在启动或运行时直接报错）。
4. 创建完成后点击实例卡片上的启动按钮，就绪后即可进入该本地实例的 WebUI；在实例菜单的「管理实例」中可重置登录凭证、打开实例目录、查看日志、导出运行数据，源码模式实例还可进行包管理（桌面端），切换版本位于顶层菜单（桌面端可同时切换运行方式）。
5. 首次使用本地实例前，建议在“设置 → 下载”中按所在网络选择 PyPI 镜像站、GitHub 下载源（可测速）以及代理模式。Windows 上本地实例数据默认保存在安装目录的 `userdata\olivos` 下，安装器已授予当前用户修改权限。

## 导入与导出

- **本地实例数据包**：本地实例卡片菜单 →「导出运行数据」。压缩包仅包含核心运行数据，会提示其中含有账号与插件配置等敏感信息，请妥善保管；实例运行中时需要先确认停止再导出。添加下拉菜单与空状态菜单提供「从数据包导入」，导入前会展示文件数量与解压大小摘要，可调整实例名称、版本 tag、运行方式、端口与空的目标目录。
- **userdata 文件管理器**：右上角更多菜单 →「文件管理器」。可上传/下载文件、管理目录与实时预览图片文本；音视频使用系统默认播放器打开，桌面三平台可在系统文件管理器中打开当前目录。受保护的应用关键文件不可删除或重命名，运行中的本地实例路径会阻止修改。
- 右上角“导出”支持导出到剪贴板或生成二维码；实例卡片菜单可以导出单个实例。
- 二维码可保存到本地：移动端保存到相册，桌面端选择保存位置。
- 实例较多时二维码可能超出容量，请改用剪贴板导出。
- 导出格式为 `olivoscompanionconf://` 加 Base64 配置；这不是加密，剪贴板和二维码都会包含自动登录密码，请勿发送给不可信的人。
- 导入时相同 WebUI 地址的实例会更新，新地址会新增。

## 数据位置

- **Windows 安装版**：
  - 实例与版本缓存：`%APPDATA%\com.olivosteam\olivos_companion`
  - WebView2 数据：`%LOCALAPPDATA%\com.olivosteam\olivos_companion\WebView2`
- **Windows 便携版**：数据保存在 exe 同目录的 `userdata` 中；目录里的 `portable.flag` 表示便携模式。
- **本地 OlivOS 实例**：
  - Windows：安装版 `<安装目录>\userdata\olivos\`，便携版 `<exe 目录>\userdata\olivos\`
  - macOS：`~/Library/Application Support/com.olivosteam.olivos_companion/olivos/`
  - Linux：`$XDG_DATA_HOME/com.olivosteam.olivos_companion/olivos/`（默认 `~/.local/share/...`）
  - Android：应用私有数据目录下的 `olivos/`
  - 桌面平台可在“本地实例设置”中覆盖以上目录，每个实例创建时也可单独指定实例目录；Android 完整版固定使用默认目录，设置与创建/导入对话框不提供目录修改入口（旧版本保存的目录覆盖与已有实例目录保持不变）。
- **Android / iOS / macOS**：数据由系统应用沙盒管理。
- 自动登录密码保存到系统安全存储；Windows 使用 DPAPI 并绑定当前用户，复制便携目录到其他用户或电脑后需要重新输入密码。
- 更详细的目录和版本迁移说明见 [数据与运行目录](docs/data-layout.md)。

## 许可证

本项目使用 GNU Affero General Public License v3（AGPL-3.0）发布，完整协议文本见 [LICENSE](LICENSE)。

Dart/Flutter 依赖组件的版本与许可证可在应用内「关于 → 版本 → 组件与许可证」查看；Android Python/Chaquopy、Linux WPE WebKit 及系统库、Windows VC++ 运行库等原生与运行期第三方组件的声明见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)。该文件也会随各平台安装包/便携包分发。

安装器的中文界面展示基于开放原子开源基金会「源译识」项目整理的中英双语参考译文；该译文为非官方译文，不具法律效力，以英文原文为准：

- 参考译文来源：<https://legal.openatom.tech/zones/licenses/article/mJh21bfxVv6>
- 英文原文：<https://www.gnu.org/licenses/agpl-3.0.en.html>

## 开发

开发环境、构建与发布、Android 签名和原生调试说明见 [开发文档](docs/README.md)：

- [开发环境与磁盘约定](docs/dev-environment.md)
- [CI 与构建](docs/ci.md)
- [Visual Studio 调试](docs/visual-studio.md)
- [数据与运行目录](docs/data-layout.md)

## 声明

OlivOS 名称、图标及相关品牌归 OlivOS 项目及其贡献者所有。OlivOS 本体以 AGPL-3.0 许可发布，由本应用下载的 OlivOS 源码遵循其自身许可证。

> 世界是属于每一个人的。要创造一个充满逻辑并尊重每一个人的世界。
>
> ——А. Бабуров, А. Гутнов, И. Лежава и др.《Новый элемент расселения: на пути к новому городу》. Москва: Стройиздат, A.D. 1966.
