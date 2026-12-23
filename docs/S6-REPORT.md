# S6 报告：打包发布

> 版本 **0.6.0+6** · Inno Setup 6.7.3 · 2026-12-23

## 一、产出（`dist/`）

| 文件 | 大小 | 说明 |
|---|---|---|
| `AnimeClient-0.6.0-portable/` | 83 MB / 33 文件 | 便携目录，双击 `anime_client.exe` 直接用 |
| `AnimeClient-0.6.0-portable.zip` | 34.7 MB | 便携压缩包（含 LICENSE / NOTICE / README） |
| `AnimeClient-Setup-0.6.0.exe` | 27.1 MB | Inno Setup 安装包 |
| `anime-client/` | — | 运行时用的那份（和 Release 同步） |

Setup SHA256：`97C805F828FC5089DFCAECAF433ED7E3C41182B744F42001865EBD04EEF897DA`

## 二、一条命令出包

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_release.ps1
```

流程：读 `pubspec.yaml` 版本 → `flutter build windows --release` → 拷到便携目录 → 打 zip
→ `ISCC installer\anime-client.iss /DAppVersion=…` → 同步 `dist\anime-client` → 打印 SHA256。

开关：`-SkipBuild`（只打包不编译）/ `-SkipInstaller` / `-NoZip`。

前置：Inno Setup 6（默认路径 `C:\Program Files (x86)\Inno Setup 6\ISCC.exe`）。

## 三、版本号

- `pubspec.yaml`：`version: 0.6.0+6`（Windows 资源版本自动跟随）
- `lib/core/constants/app_info.dart`：`version = '0.6.0'`、`stage = 'S6'`
- 设置 → 关于 / 我的 页显示 `0.6.0`（去掉了“骨架”字样）
- 实测 exe 文件版本 `0.6.0+6`

## 四、安装器做了什么

- 按用户安装（`PrivilegesRequired=lowest`），默认目录 `{autopf}\Anime Client`；
- 组件：主程序 + 全部 DLL + `data/` + `LICENSE` / `NOTICE.md` / `README.md`；
- 开始菜单快捷方式 + 可选桌面快捷方式；
- 安装完可勾选「立即运行」；带卸载程序（开始菜单 + 应用列表）；
- **卸载保留用户数据**（`%APPDATA%\anime-client`），重装后记录还在；
- 图标用 `windows/runner/resources/app_icon.ico`，Setup 自身也是这个头像；
- 安装向导是英文（Inno Setup 6 不自带简体中文语言包）。

## 五、冒烟测试（已跑）

| 步骤 | 结果 |
|---|---|
| 静默安装到临时目录 | ✅ exit 0，33 文件 83 MB，LICENSE 存在，data/app.so 存在 |
| 启动已安装的 exe | ✅ 正常启动、截图成功 |
| 静默卸载 | ✅ exit 0，目录被删光 |
| 卸载后用户数据 | ✅ `%APPDATA%\anime-client\...\anime_client.sqlite` 还在 |

## 六、注意

- `dist/` 在 `.gitignore` 里，协议是「源码进仓库，二进制发 Releases」；
- 以后接弹弹 / 加源**不需要重做 S6**，只要再跑一次这条命令（版本号 +0.0.1）。
