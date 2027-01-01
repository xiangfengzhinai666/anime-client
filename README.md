# 追番客户端（AniCh 形态复刻 · 个人自用）

Windows 优先的追番客户端，参照 [Sle2p/AniCh](https://github.com/Sle2p/AniCh) 的产品形态**重新实现**（非 fork：上游无 LICENSE，且其 1.5.x 版本不开源）。

> 当前状态：**v0.8.4 测试版** · [AcFun 与 XDM 免登录播放](docs/S7.4.4-REPORT.md) · [客户端内观看与免登录短片](docs/S7.4.3-REPORT.md) · [免登录优先](docs/S7.4.2-REPORT.md) · [分源搜索与平台观看](docs/S7.4.1-REPORT.md) · [播放源管理](docs/S7.4-REPORT.md) · [独立番剧资料与收录](docs/S7.6.2-REPORT.md) · [放送状态与周表校正](docs/S7.6.1-REPORT.md) · [新番周表与待追](docs/S7.6-REPORT.md) · [手动匹配与自动换线](docs/S7-REPORT.md)。支持在客户端内打开 YouTube、ABEMA 和 B 站的选集页。AcFun 免费集、手动选择的 XDM、经典短片、次元城、媒体文件夹、免登录 WebDAV 和本地文件使用原生播放器。
> 阶段报告：[S3](docs/S3-REPORT.md) · [S3 复验](docs/S3-VERIFY.md) · [S4（进行中）](docs/S4-REPORT.md) · [S4 长播测试](docs/S4-LONGPLAY.md) · [S5](docs/S5-REPORT.md) · [加新源](docs/ADD-SOURCE.md) · [S6 打包](docs/S6-REPORT.md) · [S7 计划](docs/S7-PLAN.md) · 待办与延后项：[docs/BACKLOG.md](docs/BACKLOG.md)  
> 阶段报告：[S0](docs/S0-REPORT.md) · [S0 复验](docs/S0-VERIFY.md) · [S1](docs/S1-REPORT.md) · [S1 复验](docs/S1-VERIFY.md) · [S2](docs/S2-REPORT.md)

![S0 自检窗口](docs/assets/s0-selfcheck.png)

## 品牌

图标取自本地素材（个人使用），七档 ICO 覆盖 16–256 px；换图一条命令：

```powershell
python scripts/gen_icon.py "D:\pics\fav.jpg" --crop 0.84
flutter build windows --release
```

![图标各尺寸](docs/assets/icon-sizes.png)

## 免登录看番

打开“搜索 → 游客片单”，选择 AcFun 的“播放第 1 集”或“选集”。单选 AcFun 可以浏览当前索引的 27 部番剧，实际免费范围以播放时为准。XDM 是第三方站点，仅在主动选择后查询，可以在搜索页单独切换。详见[入口筛查与验证结果](docs/S7.4.4-REPORT.md)。

## 快速开始

```powershell
flutter pub get
flutter test                        # 运行全部测试
flutter run -d windows              # 开发运行
flutter build windows --release     # 产出 build\windows\x64\runner\Release\anime_client.exe
```

内置平台页面使用 Microsoft Edge WebView2 Runtime。首次构建会校验并解压指定版本的 WebView2 SDK，离线构建方法见 [工具链](docs/TOOLCHAIN.md)。

Windows 的发布构建建议放在纯英文路径下。若出现 gen_snapshot 无法读取 app.dill，请在纯英文路径重新构建。

工具链版本与路径见 [docs/TOOLCHAIN.md](docs/TOOLCHAIN.md)（含代理、截图、已知坑）。

## 目标（Tier 1：能看）

- 首页 / 番剧索引 / 搜索 / 详情 / 剧集
- 播放器：多线路、选集、倍速、全屏、快捷键、续播
- 弹幕：自研引擎（轨道 / 碰撞 / 描边）+ 多路弹幕数据 + 关键词屏蔽
- 追番（想看 / 在看 / 看过）、观看历史
- 打包为可双击运行的 exe

## 主要目录

```
lib/
├─ app/        主题令牌 · go_router · AppShell（宽屏侧栏/窄屏底栏）· Riverpod 注入
├─ core/       日志 · 全局错误兜底 · drift(SQLite) · 路径 · 开发开关
├─ features/   home / browse / search / library / profile / settings
│              ├─ catalog/  元数据与跨站匹配（次元城、B 站、AniList）
│              └─ play / danmaku / history  播放、弹幕、观看记录
└─ dev/        自渲染截图（DSH_SHOT）
```

约定：`features` 只通过 `app/providers` 暴露的 DAO 访问数据，不直接碰 drift；`core` 不依赖 UI。

![S2 首页](docs/assets/s2/0-home.png)

## 技术选型

| 层 | 选型 | 说明 |
|---|---|---|
| 框架 | Flutter | 一套代码，后续可出 Android |
| 播放 | media_kit (libmpv) | 硬解 / HLS / 截图 / 倍速 |
| 状态管理 | Riverpod | 可测、依赖清晰 |
| 本地存储 | drift (SQLite) | 历史、追番、进度、弹幕缓存 |
| 源接入 | 搜索与详情使用适配器 | 原生线路与平台网页分别处理 |

## 阶段划分

| 阶段 | 内容 | 状态 |
|---|---|---|
| S0 | 环境（Flutter SDK / VS Build Tools） | ✅ 完成（已复验） |
| S1 | 骨架（主题 / 路由 / 导航 / 本地库） | ✅ 完成 |
| S2 | 数据层（网络 / 双源元数据 / 缓存 / 详情页） | ✅ 完成 |
| S3 | 播放器（次元城源 + 本地文件） | ✅ 完成（已复验） |
| S4 | 弹幕引擎 + 多路数据 | 🚧 进行中（次元城 + B站 已通） |
| S5 | 追番 / 收藏 / 历史 | ✅ 完成 |
| S6 | 打包（exe / 安装器） | ✅ 完成 |
| S6.1 | 续播、历史、匹配与设置修复 | [自动化测试通过](docs/S6.1-REPORT.md)，用户已完成联网及长播复验 |
| S7.0–7.3 | 番剧映射、播放源注册、自动换线、弹幕路由 | Windows 测试版 |
| S7.4–7.4.3 | 片源管理、游客搜索、平台内置选集、经典短片 | Windows 测试版 |
| S7.5 | 更多弹幕服务 | 等待接口条件 |
| S7.6 | 新番周表、应用内更新提醒、追番联动 | Windows 测试版 |
| S7.6.1 | 放送状态校正、归档、首页排期与跨季待追 | Windows 测试版 |
| S7.6.2 | 独立资料周表、本站收录筛选、分集校验 | Windows 测试版 |
| S7.7 | 真实换线、长播与升级回归 | 待验证 |
| S8 | 超分 / 下载 / PIP / Android（Tier 3） | 待开始 |

## 约定

- 仓库公开，项目源码采用 MIT 许可，第三方组件见 NOTICE.md。
- 不提交任何账号、token、cookie；登录态仅存本机（Windows DPAPI 加密）。
- 每个阶段一个 commit / tag，便于回滚。

## 致谢

产品形态参考 [Sle2p/AniCh](https://github.com/Sle2p/AniCh)（仅参考设计，未使用其代码）。

## 许可

- 本项目代码：[MIT](LICENSE)
- 随包携带的第三方二进制（libmpv / ANGLE / SQLite）：见 [NOTICE.md](NOTICE.md)
- 个人学习用途，不提供任何内容服务；番剧与弹幕数据来自第三方公开接口。
