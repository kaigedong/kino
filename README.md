# Kino for macOS

飞牛相册的 Mac 原生客户端。SwiftUI，macOS 26+，用系统自己的 Liquid Glass。

## 跑起来

```bash
./tools/bundle.sh          # 构建 build/Kino.app
open build/Kino.app
```

没有 Xcode 工程，没有依赖。`Package.swift` 是 SwiftPM，`tools/bundle.sh` 把它包成真正的 .app（Info.plist、ad-hoc 签名）。

## 登录

用**和网页完全相同的方式**登录：点「在网页里登录」，App 内嵌 `WKWebView` 打开飞牛自己的登录页，你在里面登录，App 收集该主机名下的会话 cookie（当前版本是 `osrt` + `ost`，早期是 `Trim-MC-token`），整串存下来原样回传。没有重写登录、没有独立账号体系，所以两步验证、密码策略变化、cookie 改名都照常工作。

自签证书由 App 针对**你输入的那一个主机**接受（`HostTrust` / `WKWebView` 的 challenge 处理），不放开到任何其他域名。

## 已验证

`./tools/verify.sh <base> "<cookie-header>"` 会把数据层单独编译出来，对着真实服务器跑一遍。九项全通过：

```
PASS  user/info                — you · admin=true
PASS  gallery/timeline         — 1522 天
PASS  gallery/getList 某天     — 7 张 · 首张 3072×4096 photo
PASS  缩略图 → 图像            — 13150 字节 · 240×320
PASS  album/list               — 72 个 · 首个 Camera (1639 项)
PASS  ai-person/list           — 55 人
PASS  ai-smart-rec/categories  — 22 个场景
PASS  explore/geos             — 19 个地点
PASS  album_grant/list_to_me   — 1 个分享
```

覆盖了：自签证书信任、`authx` 签名、信封解码、模型解码、缩略图下载与解码。

签名算法在 `Sources/Kino/Net/Signer.swift` 顶部有完整推导，并已用两个真实响应验证过（`/busapi/base`、成长时间轴）。

## 结构

```
Sources/Kino/
  KinoApp.swift            入口
  Design/Theme.swift       设计令牌 + 玻璃材质修饰器
  Net/Signer.swift         authx 签名（已验证）
  Net/FnOSClient.swift     所有端点、TLS 信任、缩略图路径
  Model/Models.swift       Photo / Album / TimelineDay / Person …
  Store/AppModel.swift     状态与加载
  Store/Thumbnails.swift   图像缓存
  Views/                   连接、时间轴、相册、人物、探索、查看器、播放器
tools/
  bundle.sh                打成 .app
  verify.sh                对真实服务器验证数据层
```

## 已实现的界面

- **照片**：按天的时间轴，每天一行或数行**等高自适应**照片（保留原始比例，从不裁成正方形）
- **相册**：海报墙 + 相册详情；宝宝相册走成长时间轴（每天带年龄），普通相册走 `album_id` 过滤
- **人物**（55 张脸）、**场景**（22 类）、**标签**、**地点**（19 处）
- **收藏**、**回收站**、**分享给我**、**分享链接**（可复制链接）
- **搜索**：文件名 / 标签 / 地点关键词
- **查看器**：全屏、`←` `→` 翻页、`esc` 返回、文件名 / 时间 / 尺寸 / 体积
- **视频**：交给系统播放器，带上会话 cookie 与签名

## 写操作

POST 的签名已破解：`payload = md5(原始 body 字节)`，其余与 GET 相同。
所以收藏、移到回收站、恢复、彻底删除、清空回收站、AI 描述搜索都已可用，
并且用一次真实可逆的收藏往返验证过。

多选批量、新建/加入相册、人物详情也都接上了。

还没做：上传（差一对 `token`/`secret` 凭证）、创建分享、场景/标签/地点的详情
（服务端忽略这些筛选参数）。接口上的坑都记在 [`docs/api-notes.md`](docs/api-notes.md)。

## 验证用的调试开关（仅 DEBUG 构建）

```bash
KINO_COOKIE="osrt=…; ost=…" KINO_SECTION=trash KINO_OPEN=1 ./build/Kino.app/Contents/MacOS/Kino
```

`KINO_COOKIE` 预填会话，`KINO_SECTION` 指定初始分区，`KINO_OPEN=1` 直接打开最新一天的第一张照片。

## 还没做

上传、创建分享、场景/标签/地点的详情（服务端忽略这些筛选参数）。
视频播放的鉴权头用的是未公开键，还要真机验一次。

## 文档

| 文档 | 内容 |
| --- | --- |
| [`docs/architecture.md`](docs/architecture.md) | 两个 target 怎么切分，数据层与视图层的边界 |
| [`docs/api-notes.md`](docs/api-notes.md) | fnOS 接口实测记录：签名、信封、三个会骗人的接口 |
| [`docs/login.md`](docs/login.md) | 登录：WebView 会话与原生 RSA/AES 两条路 |
| [`docs/live-photo.md`](docs/live-photo.md) | 实况照片的动态怎么取、为什么要走回环代理 |
| [`docs/building.md`](docs/building.md) | 构建 macOS 与 tvOS，模拟器的验证开关 |
| [`docs/install-apple-tv.md`](docs/install-apple-tv.md) | 装到 Apple TV：atvloadly 的 API 流程与踩过的坑 |
