# BaiduDrive for macOS

把百度网盘挂载为 macOS **文件提供者（File Provider）** 的第三方客户端：
访达中以「文件提供者域」形式浏览/读写网盘文件，支持空格键 QuickLook
预览与视频流媒体播放。

> 非官方项目。网盘引擎使用百度官方 macOS 客户端内的私有动态库
> （`libbrowserengine.dylib` 及其依赖），**二进制版权属于百度，本仓库不包含
> 这些二进制**，需自行从官方客户端提取，见下文「获取引擎二进制」。

## 目录结构

```
build.sh                    一键构建脚本（详情见「构建逻辑」）
scripts/fetch-runtime.sh    从官方客户端提取引擎二进制的脚本
BaiduPanSDK/                引擎的 ObjC 封装层（XCFramework）
  Sources/BaiduPan/include/   公开头文件 BDPClient.h / BDPModels.h
  Sources/BaiduPan/objc/      封装实现：dlopen 引擎 + 参数绑定 + REST API
  Resources/Runtime/          引擎二进制存放处（git 忽略，需自行提取）
  Resources/BundleResources/  引擎资源存放处（cacert.pem/default.db/模块列表，git 忽略）
  Resources/js/               引擎 FFI 绑定资料（供 JS/Node 消费者参考）
  Tests/bdptest.m             端到端冒烟测试（列目录 + 下载小文件）
  build/                      构建产物：BaiduPan.xcframework + Runtime.bundle（git 忽略）
BaiduDrive/                 macOS 应用（4 个进程目标）
  BaiduDrive/                 主 App：SwiftUI 界面、登录、FileProvider 域管理
  BaiduDriveAgent/            常驻后台代理：唯一持有引擎进程的 XPC 服务
  BaiduDriveFileProvider/     FileProvider 扩展（访达集成）
  BaiduDriveQuickLook/        QuickLook 预览扩展
  Shared/                     各进程共享代码：XPC 协议、凭证存储、配置
  project.yml                 XcodeGen 工程描述（xcodeproj 由它生成）
dist/                       最终产物 BaiduDrive.app（git 忽略）
```

## 架构（为什么有四个进程）

```
访达 ──► BaiduDriveFileProvider (系统扩展, 无权跑引擎)
              │  XPC: TEAMID0000.dev.nvme0n1p.baidudrive.xpc
QuickLook ──► BaiduDriveQuickLook (预览扩展)
              │  XPC 同上
主 App ─────► BaiduDrive (SwiftUI, 登录/UI)
              │  XPC 同上
              ▼
        BaiduDriveAgent (SMAppService 常驻 LaunchAgent)
              唯一 dlopen libbrowserengine.dylib 的进程
              持有登录态、执行上传下载、内嵌 127.0.0.1 HLS 服务
```

引擎是单体单例且线程模型脆弱（退出时不调用 `shutdownEngine` 会在
libc++abi 里崩溃），因此只有**一个进程**（Agent）加载它；其余三个进程
全部通过 XPC 代理访问。文件列表/上传/下载/配额/流式地址都在
`Shared/BDPXPCProtocol.swift` 一个协议里。

## 环境要求

- macOS 13.0+，**Apple Silicon（arm64）**——上游引擎只发布 arm64 切片
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- Apple 开发者证书（免费证书即可）。仓库内 Team ID 为占位符 `TEAMID0000`，
  构建前必须替换成你自己的（10 位大写字母数字），签名身份默认用通用的
  `"Apple Development"` 自动匹配。涉及位置：`project.yml` 的
  `DEVELOPMENT_TEAM`、`Shared/BDPSharedConfig.swift` 的
  `teamID`/`appGroupID`/`machServiceName`、四个 entitlements 的 app group、
  `BaiduDriveFileProvider/Info.plist` 的 DocumentGroup、Agent plist 的
  MachServices 键，以及生成的 `project.pbxproj`。一条命令全部替换：

  ```bash
  grep -rl TEAMID0000 --exclude-dir=build --exclude-dir=.git . | xargs sed -i '' 's/TEAMID0000/你的TEAMID/g'
  ```

  （XPC 服务名以 Team ID 为前缀是 SMAppService 的硬要求，漏改任何一处
  都会导致 XPC 连接失败或签名错误。）
- 官方百度网盘 macOS 客户端（Apple Silicon 版，提取引擎二进制用）

## 获取引擎二进制（构建前置，必须）

引擎二进制不入库（版权属于百度）。安装官方客户端后运行：

```bash
scripts/fetch-runtime.sh /Applications/BaiduNetdisk.app
```

脚本在官方 app bundle 内按文件名搜索并拷贝到：

- `BaiduPanSDK/Resources/Runtime/` — 12 个二进制（平面布局，**必须**）：
  `libbrowserengine.dylib`（引擎本体）、`libdls/libkernel/libbnusdk/
  libbtsdk/libnetbase/libminosagent/libsyncengine/libentsyncengine/
  libsecsdk.dylib`、`netdisk_service`、`baidunetdiskhost`（辅助可执行）
- `BaiduPanSDK/Resources/BundleResources/` — `cacert.pem`、`default.db`、
  `BaiduNetdiskModuleList.db`（三个文件均不入库，全部由脚本从官方客户端提取）

提取完成后脚本会自动对照 `BaiduPanSDK/Resources/runtime.sha256` 校验哈希。
该文件钉住了本封装层逆向/测试时所用的上游版本（引擎
`libbrowserengine 1.3.7.35`，对应官方客户端 8.10.x arm64）全部文件的
SHA-256。不一致只是**警告**不是失败——`browser_engine_*` ABI 跨版本通常
稳定，但新哈希组合未经测试；引擎行为异常时回退到 8.10.x 客户端提取。
手工校验：

```bash
(cd BaiduPanSDK/Resources && shasum -a 256 -c runtime.sha256 --ignore-missing)
```

布局约束（逆向验证得出，写死在引擎里）：

1. 所有 dylib 必须**平铺**在同一目录——`libbrowserengine` 通过
   `dladdr(自身)` 的相对路径解析兄弟库与辅助可执行文件；
2. `libbrowserengine` 还会按 `realpath(dladdr)/../Resources/` 打开
   `cacert.pem`、`default.db`、`BaiduNetdiskModuleList.db`，所以
   运行时 bundle 必须是 `Contents/Frameworks/<二进制>` +
   `Contents/Resources/<三个资源文件>` 的配对结构（`BaiduPanSDK/build.sh`
   会自动摆好）；
3. 引擎必须以 `RTLD_LOCAL` 加载。`RTLD_GLOBAL` 会把 openssl/cronet 符号
   插入到兄弟库之间，导致响应解析失败（列表报 99998 failparse，已验证）。

## 构建逻辑

一条命令：

```bash
bash build.sh
```

### 第 1 步：`BaiduPanSDK/build.sh` — 构建 XCFramework + 运行时资源 bundle

纯 clang 命令行构建，不用 Xcode 工程：

1. 用 `clang -arch arm64 -mmacosx-version-min=12.0 -fobjc-arc -fmodules`
   把 `Sources/BaiduPan/objc/*.m` 编译为 `.o`；
2. 链接成动态库 framework：标准 macOS 版本化布局
   `Versions/A/{BaiduPan,Headers,Modules,Resources}` + 顶层符号链接，
   `-install_name @rpath/BaiduPan.framework/Versions/A/BaiduPan`；
   注意这是**纯封装层**——它 `dlopen` 引擎而不链接引擎，所以没有引擎
   二进制也能编译（引擎二进制只在运行时需要）；
3. `xcodebuild -create-xcframework` 打包为 `build/BaiduPan.xcframework`
   （仅 macos-arm64 一个切片）；
4. 组装 `build/BaiduPanRuntime.bundle`：
   - `Contents/Frameworks/` ← `Resources/Runtime/` 全部二进制
   - `Contents/Resources/` ← `cacert.pem`/`default.db`/`BaiduNetdiskModuleList.db`
     + `Resources/js/`（FFI 绑定资料）
   - 二进制与资源分置的原因见上文「布局约束」。xcframework 无法携带资源，
     所以资源以独立 `.bundle` 形式分发，由 App 拷贝进自己的 bundle。

### 第 2 步：XcodeGen + xcodebuild 构建 App

```bash
cd BaiduDrive
xcodegen generate          # project.yml -> BaiduDrive.xcodeproj
xcodebuild -scheme BaiduDrive -configuration Release \
    -derivedDataPath build/DerivedData build
```

关键点：

- 四个 target（App / Agent tool / FileProvider / QuickLook）都 link 同一个
  `../BaiduPanSDK/build/BaiduPan.xcframework`；只有 App `embed: true`，
  即 framework 只随 App 拷贝一份进 `Contents/Frameworks/`，扩展与 Agent
  靠 `@rpath` 找到它（`LD_RUNPATH_SEARCH_PATHS` 已配置）；
- App 的 **post-build 脚本**（project.yml 内）把三样东西塞进 bundle：
  `BaiduDriveAgent` 可执行 → `Contents/MacOS/`；
  LaunchAgent plist → `Contents/Library/LaunchAgents/`（SMAppService 注册的
  硬性位置要求）；`BaiduPanRuntime.bundle` → `Contents/Resources/`；
- `CODE_SIGN_STYLE: Manual` + Hardened Runtime。FileProvider/QuickLook 扩展
  与 SMAppService 都要求有效签名，四个 target 共用 entitlements 里的
  app group（`TEAMID0000.dev.nvme0n1p.baidudrive`）实现 XPC 与共享数据目录。

### 第 3 步：导出与注册（`build.sh` 余下部分）

1. 产物拷到 `dist/BaiduDrive.app`，并先从 pluginkit **反注册**构建目录里
   的 appex（否则系统继续指向 DerivedData 路径），再删除 DerivedData 里的
   app 副本；
2. `lsregister -f -R -trusted` 注册 LaunchServices；
3. `pluginkit -a` 注册 FileProvider / QuickLook 扩展并 `pluginkit -e use`
   启用。

### 首次运行

1. 打开 `dist/BaiduDrive.app`。App 用 `SMAppService.agent(plistName:)`
   注册常驻 Agent——首次需在 **系统设置 → 通用 → 登录项与扩展** 中允许；
2. 登录两条路：
   - **网页登录**：内置 WKWebView 打开 passport.baidu.com，抓到
     BDUSS/STOKEN 后走 `loginStateFromWebCookies` 换 sign_key；
   - **导入官方客户端登录态**：若本机官方客户端登录过，Agent 以一次性
     子进程（`--import-official`，因引擎不可重复初始化）读取其加密存储
     （`get_setting(local_info,userInfo)` + `decrypt`）导入凭证；
3. 凭证持久化在 App Group 容器 `login_state.dat`；引擎数据/缓存隔离在
   `EngineData/`（传 nil 则与官方客户端共享 sqlite store——两个 App 同时
   运行会抢 WAL 文件，生产环境务必隔离）。

### SDK 冒烟测试

```bash
# 编译 Tests/bdptest.m 链接 xcframework，传入 runtime bundle 的 Frameworks 目录
clang -arch arm64 -mmacosx-version-min=12.0 -fobjc-arc -fmodules \
    -F BaiduPanSDK/build -framework BaiduPan -framework Foundation \
    BaiduPanSDK/Tests/bdptest.m -o /tmp/bdptest
/tmp/bdptest BaiduPanSDK/build/BaiduPanRuntime.bundle/Contents/Frameworks /tmp/bdp_test_dl
# 流程: 初始化引擎 → 官方 store 取凭证 → 登录 → 列 "/" → 下载最小文件 → 校验字节
```

## 引擎使用约束（封装层已封装，列出以供调试）

- 单进程单例；`shutdownEngine` 必须先于进程退出调用，且之后同进程不可
  再初始化（引擎线程拆卸会崩 libc++abi）；
- `fetch_file_list` 参数顺序是 **cid 在前 dirPath 在后**，传反返回错误 11；
- 下载 JSON：`[{"md5","size","server_path","is_dir":0,"local_path"}]`；
- 回调函数指针必须整个进程生命周期保持引用。

更多 FFI 细节（320 个函数签名 + 129 个回调原型、koffi 用法）见
`BaiduPanSDK/Resources/js/README.md`。

## 法律与免责

百度网盘引擎二进制（`libbrowserengine.dylib` 等）为百度公司专有财产，
本仓库不分发。仅限个人学习研究，使用即表示遵守百度网盘用户协议；
请勿用于商业用途或对外分发含二进制的构建产物。
