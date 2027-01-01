# 第三方组件与许可

本项目自身代码使用 [MIT](LICENSE) 许可。

仓库里随包携带了以下**二进制/归档**，它们各有自己的许可，分发时请保留本说明：

| 组件 | 用途 | 许可 | 上游 |
|---|---|---|---|
| libmpv（`mpv-dev-x86_64-20230924-git-652a1dd.7z`） | 播放内核（`media_kit` 依赖） | GPLv2+ / LGPL（取决于构建选项） | https://github.com/mpv-player/mpv |
| ANGLE（`ANGLE.7z`） | Windows 上把 OpenGL ES 转到 D3D | BSD-3-Clause | https://chromium.googlesource.com/angle/angle |
| SQLite（`sqlite3.dll`） | 本地数据库（`drift` 依赖） | Public Domain | https://sqlite.org |
| Media Kit | Flutter 播放器封装 | MIT | https://github.com/media-kit/media-kit |

## 说明

- 仓库里包含这些二进制只是为了「**离线可构建**」：本机无法直连 GitHub Releases，
  构建时若现下载就会失败（详见 `docs/TOOLCHAIN.md`）。
- 若你要再分发本项目的构建产物，请自行确认上述组件的许可义务
  （尤其是 libmpv 的 GPL/LGPL 条款：需要提供对应源码或指向上游的获取方式）。
- 本项目为个人学习用途，不提供任何内容服务；所有番剧、弹幕数据均来自第三方公开接口，
  与项目作者无关。

## 游客片单数据

[bangumi-data](https://github.com/bangumi-data/bangumi-data) 0.3.242，
由 bangumi-data 贡献者提供，按 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) 使用。
本项目筛选、去重并重新排列了标题、日期和平台编号，生成 assets/guest.json。
原许可适用于该数据。平台和原作者未为本项目背书。片单不含视频文件。

## Windows 内置平台页面

[Microsoft.Web.WebView2](https://www.nuget.org/packages/Microsoft.Web.WebView2/1.0.3537.50) 1.0.3537.50，静态链接 WebView2Loader。构建产物随附 `licenses/WebView2/LICENSE.txt` 和 `licenses/WebView2/NOTICE.txt`。系统 WebView2 Runtime 单独提供。

## 经典短片

以下影片由 Wikimedia Commons 托管，条目页标注为公有领域。客户端只保存片名、时长与文件路径，播放时从 Commons 请求原片或转码流。

- [The Animal Olympics (1928)](https://commons.wikimedia.org/wiki/File:The_Animal_Olympics_(1928).webm) · Yasuji Murata
- [Tarô-san no kisha (1929)](https://commons.wikimedia.org/wiki/File:Tar%C3%B4-san_no_kisha_(1929).webm) · Yasuji Murata
- [Kobu-tori Jiisan (1929)](https://commons.wikimedia.org/wiki/File:Kobu-tori_Jiisan_(1929).webm) · Chuzo Aoji、Yasuji Murata

## 免登录番剧片单与播放

[AcFun](https://www.acfun.cn/bangumilist) 提供番剧条目、免费标记和播放信息。内置片单为 2027-01-01 抽样的条目索引。XDM 为用户单独选择的第三方服务。客户端不托管或随包分发这些视频，站点内容及权利归相应权利人所有，使用范围受站点条款、地区和授权限制。
