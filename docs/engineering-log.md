# Engineering log

Internal engineering notes (architecture changes, benchmark numbers, test infrastructure), kept in Chinese as
written. User-facing release notes are in [CHANGELOG.md](../CHANGELOG.md). Issue numbers refer to the project's
original private repository.

下面是 `CHANGELOG.md` 改为面向用户的格式之前的全部内容，原样保留。此后的工程笔记继续追加在 `## Unreleased`。

## Unreleased

## 0.7.0 — 2026-12-06

- 界面与文档（#192 / #193）：按 Tahoe Glass Utility 视觉体系完成菜单栏面板、项目详情浮窗、直传流程、首跑/Token 录入、三标签设置窗口与桌面 Widget 全套 UI 重构（macOS 26+ Liquid Glass、macOS 14–15 材质回退、无障碍透明/动效回退与 AppIcon 重绘），并重写面向安装与使用的 README 及配套截图。
- 发版（0.7.0）：版本号升至 `0.7.0`（build `10`），沿用未公证 / ad-hoc 签名打包切分 `v0.7.0`。

## 0.6.0 — 2026-12-02

- 公开身份（#188）：README / 发版文档 / 设置「关于」链接 / cask homepage / issue 模板改为 `digit-life/FlareBar`；首发形态为源码构建（未公证），公证与官方 cask 仍见 #187。
- 测试 / CI：GitHub-hosted `macos-26` 上 Swift Testing 进程内并行会饿死 `PollingEngine` 循环（5s `waitFor`/`waitUntilCount` 超时）；Debug stdlib 的 stack allocator 还会在 `startPrefetches…` 上 SIGABRT（`freed pointer was not the last allocation`）。轮询相关套件改为 `.serialized`、等待放宽到 30s。公开 runner 跑 `swift test -c release --no-parallel`，失败再试一次。不关测试、不改回自托管 runner。
- 整仓审查 P3 修复（6 项）：详情 NSPanel 定位复用 `PopoverPlacement.origin`（锚点 = 图标矩形下移 8pt，图标屏取相交面积最大者，不可见时退回主屏；旧的居中算法留作无屏信息时的兜底）。`SiteCollector` 的 walk / 散文件拖入路径新增非常规文件拒绝（`.isRegularFile`，新 `SiteCollectorError.unsupportedFileType(path:)`）——FIFO 被当作 0 字节文件收录后 `Data(contentsOf:)` 会在 open 上永久阻塞且 Task.cancel 打不断；mkfifo 夹具证明扫描阶段即失败。`AccountStore.addToken` 多账号中途 Keychain 写失败改为回滚本次已写的内存 tokens / 代际 / 账本行状态（undo 栈，循环内无 await 故对 MainActor 原子），`hasAnyToken` 与账本保持同键；Keychain 已写条目有意不回删（token 已验证，下次 restore 接回）。`revoke` / `revokeAll` 不再用 `try?` 吞 Keychain 删除失败：返回失败（`@discardableResult`）+ `TokenFlowLog.keychainDeleteFailed` 日志，AppModel 存 `revokeFailureMessage` 透到设置页红字（`TokenOnboarding.revokeKeychainFailureMessage`，与录入失败 Keychain 句式同源）。API 路径段统一经 `CloudflareClient.apiPath` 逐段百分号编码（`urlPathAllowed` 去掉 "/"；`requestURL` 经 `URL(string:)` 原样保留转义，appending(path:) 会把段内 "/" 拆段、对已编码 "%" 再转义）——现状因 accountID hex 校验 / projectName 白名单安全，属防御；dashboard 深链同改。新增 `PollingWakeRaceTests`：注入受控睡眠（记录档位、按序放行、故意不响应取消）覆盖面板关闭→打开立即 tick、睡眠中途 stop()、连续 wake() 只多 tick 一次、旧计时器到点被 generation 判定拦下四个竞态。`swift test` 与 `swift test -c release` 全绿。
- 发版（#134）：release 已存在时 --publish 默认拒绝重传（FLAREBAR_FORCE_REUPLOAD=1 覆盖）；cask 加 livecheck（strategy :github_latest）；README 加 Homebrew 安装。

- 发版：工程开启 hardened runtime；Release 签名带安全时间戳且不注入 get-task-allow；`package-release.sh` 要求公证凭据、Developer ID 签名自检、`notarytool submit --wait` + `stapler staple` + `spctl --assess` 之后才打包；release workflow 传入 App Store Connect API key；设置「关于」去掉「内测包」说明。
- 测试（#146）：补 `lastErrorByAccount` 相等不写 / `replace` 清失败 / `reset`·`clear`；轮询取消不记账号失败、非 CF 错误记 `.offline`、401 走 `clear` 不记 `setError`、整轮取消保留上一轮按账号错误；空行失效优先于 loadFailed、已成功过的账号后续失败仍是 noProjects、部分失败离线原因走横幅同句。

- 开源准备收尾与 Release 优化修复（#112，Part B 拆至 #179）：补跑 macOS 全量验收时发现 Swift 6.4 `-O` 下 `withThrowingTaskGroup(of: (Int, Result<Data, Error>).self)` / `withTaskGroup(of: (Key, Result<..., Error>).self)` 会把元素里的 `page`/`index`/`token` 误读，导致 `CloudflareClient.projects`、`PollingEngine.fetchProjects` 与 `AccountStore.restore` 在 Release 构建下丢页/丢账号（Debug 正常）。三处均改用具名 `struct` 承载任务结果（`PageOutcome` / `IndexedOutcome` / `TokenOutcome`），并消除 `projects()` 中捕获 `inout group` 的嵌套函数。同时抽取 `scripts/build-offscreen-runner.sh` 统一 `scripts/bench.sh` 与 `scripts/render-screenshots.sh` 的离屏编译逻辑，兼容传统 `Modules/ + *.build/*.o` 与 Swift 6.4 SwiftBuild 扁平产物布局，并把可执行文件放回 `.build/release` 同目录以找到 `FlareBar_FlareCore.bundle`。`swift test` 与 `swift test -c release` 均为 695 tests / 64 suites 全通过，`./scripts/bench.sh` 输出 `ux_latency_ms=190.120`、`requests_total=1086`。
- 界面（#157）：详情面板部署行。`DeploymentStore.switchEnvironment` 清 `actionError`（原先只清 `lastError`，操作失败的红字会跟到另一个 tab 并盖住轮询错误）；`DeploymentActions.canRollback(_:liveProject:)`——项目不在账本里时不提供回滚（原先 canonical 为 nil 让每条成功的生产部署都显示按钮，而 `requestRollback` 静默返回），视图每次求值只查一次账本；部署行头部合并成一个带状态词的无障碍元素并可激活，时间加绝对时间 tooltip。README 的 Build logs 改成与实现一致（仅失败的构建）。
- 界面（#152）：全局热键改走 `togglePopover`（已开则收起）；详情 NSPanel 的 `performKeyEquivalent` 在 super 之后按 `ShortcutCatalog.command(matching:)` 分发面板快捷键（与菜单面板同表）；新增 `applicationShouldTerminate`——`UploadPresentation.quitWarning(uploads:)` 非 nil（上传活跃）时弹确认，默认按钮是继续上传。
- 界面（#146）：`ProjectStore.lastErrorByAccount` 记录每个账号最近一次非凭据拉取失败（成功即清；相等不写）。`TokenOnboarding` 空行新增 `.loadFailed(reason:)`：从未成功且最近失败的账号不再显示 Fetching；多账号部分失败时全局横幅为空，行内带原因。`TokenAdmission.afterDismissal`：接入成功的确认在 popover / 设置窗口关闭时收起（`AppModel.acknowledgeTokenAdmission`），0 账号的错误保留。
- 界面（#145）：详情面板加控制台出口。FlareCore `CloudflareDashboard.projectURL` / `deploymentURL`（`/<account>/pages/view/<project>[/<deployment>]`，与 wrangler 打印的链接同形）；头部「Open in Cloudflare dashboard」、每条部署的「Dashboard」、列表满页（`CloudflareClient.deploymentsPageSize`）时的「Older deployments…」。都是 `LinkText`（纯 Text + 手势），交给系统浏览器打开。
- 界面（#158）：`MinimalMainMenu` 的应用菜单加 Close Window（⌘W → `performClose:`，target 为空走响应链）。LSUIElement 应用的按键等价物只经主菜单派发，原先没有这一项，设置窗口无法用键盘关闭。
- 界面（#158 follow-up）：AppKit 在菜单 popover 获焦时也会响应该通用 `performClose:`。主菜单的 ⌘W 改派发给 `AppDelegate`，仅当 key 窗口是设置窗口或受管详情面板时启用并调用该窗口的 `performClose:`，不回退到后台窗口。
- CI：自托管 runner 的 job 把 `GIT_CONFIG_GLOBAL` 指到空文件并忽略系统 gitconfig，避免宿主机 `url.insteadOf` 把 github.com 改写到不存在的镜像，导致 `actions/checkout` fetch 失败。
- 通知（#156）：设置页如实呈现系统授权。FlareCore 新增 `NotificationAuthorization`（notDetermined / denied / authorized）与 `NotificationSettingsPresentation`（开关开着而系统拒绝时的提示文案、系统通知设置深链）；`UNAuthorizationStatus` 的映射留在 `NotificationPoster.authorization`，`AppModel.notificationAuthorization` 在设置窗口出现、应用回到前台、申请授权有结果后刷新。`DeploymentNotice` 新增 `subtitle`（项目名；正文已是项目名时为 nil）与 `threadID`（`accountID/projectID`），`UploadStore.Completion` 带上 `projectName`。README 不再暗示通知上有重试。
- 界面（#144）：项目列表键盘导航与悬停高亮。行仍是纯 Text + 手势（不引入 Button / focusable）；popover 显示期间由 AppDelegate 的本地按键监视器处理 ↑ / ↓ / Return（文本框在编辑、新建表单显示、带修饰键时放行），高亮是 `AppModel.highlightedProject`，移动规则在 FlareCore `MenuListNavigation.move`。行 tooltip 以状态词开头，VoiceOver 加按钮特征与激活动作。基准 `popover_open_ms=42.701`。
- 本地化补遗（#159）：app catalog 里 `Copy` 的 zh-Hans 值原为英文 `Copy`（state 却是 translated），改为「复制」。Widget 扩展 `CFBundleDisplayName` 原在 Info.plist 里写死中文，改为英文默认值 + `Sources/FlareBarWidget/InfoPlist.xcstrings`（en / zh-Hans；同步目录自动收编，不改工程文件）。
- 本地化（#143）：面板底部三个 `ActionText`（参数是 `String`，`Text(String)` 不查表）改由调用方 `String(localized:)`；补 `Quit FlareBar` / `unknown branch` / `aliases:` / `branch` / `Production` / `Preview` 的 catalog 条目（Widget 补 `Production`）。英文复数用 catalog 的 `en` plural variations（key 不变）：`%lld files · %@`、`Log tail (%lld lines)`、`Connected to %lld accounts: %@`、`FlareBar direct upload, %lld files`；状态栏 tooltip 在只有一个项目时改用不带数字的两句。构建产物因此多出 `en.lproj/Localizable.stringsdict`。
- 轮询预算（#155）：`PollingEngine.interval` 增加两个下限——请求量下限 `requestsPerRound ÷ (4 req/s × maxBudgetShare 0.25)` 秒（每轮请求数 = Σ⌈项目数/10⌉ + 详情 1），与 429 之后的 `Retry-After`（缺省 60s，封顶 300s）。原先 120 项目在「打开 + 部署进行中」的 5s 档占用户配额 ~65%，200 项目超限；现在 120 项目的打开档为 13s。小账号（每轮 ≤ 5 请求）的 60 / 10 / 5s 档位不变。`CloudflareClient.projectsPageSize` 取代字面量 10。
- 界面（#151）：新建项目表单在弹出生产部署确认框之前就用 `PagesProjectName.validationError` 校验（trim 后）名称，不合法时按钮禁用并在输入框下显示原因；非 ASCII 文件夹名转不出 slug 时预填为空，不再让用户确认一个 `""` 项目。确认框里的生产分支显示 `DeployTarget.effectiveProductionBranch` 的结果（留空即 main）。Core 的校验不变。
- 界面（#141）：相对时间不再冻结。`Text(date, format: .relative…)` 对同一个 (date, format) 只格式化一次（面板关再开、父视图重新求值都不重算），而 popover / 详情面板的托管控制器常驻；列表、部署时间线、头部刷新时间改为 `TimelineView(.everyMinute)` + FlareCore `RelativeTime.text(for:now:)`（不足一分钟统一显示 now），VoiceOver 行标签同源。
- 界面（#142）：上传进度区的进度条类型与说明行收进 `UploadPresentation`（`showsDeterminateBar(stage:progress:)` / `progressCaption(stage:progress:)`）：准备阶段与单桶上传用不确定进度条（按桶推进的读数在这两种情况下只有 0 和 100），准备 / 提交阶段的说明行是阶段句，0 字节不再写成 “Zero KB”。进度事件与分桶不变。
- 直传（#149）：`PagesOperations.stage` 改为异步，`SiteCollector.scan`（ditto 解压 + 目录遍历）移到 detached 任务，不再阻塞主线程。`UploadStore` 新增可观察的 `stagingProjectName` 与暂存代际：再次拖入、`clearDraft`（换项目 / 关面板 / 撤销账号）、`begin` 都会取代进行中的扫描——后台任务被取消（遍历逐项检查取消，ditto 轮询并 terminate），过期结果连同解压目录丢弃，`stage` 抛 `CancellationError`。`UploadPresentation` 新增 `.scanning`（active → finished → scanning → draft → dropZone）。顺带修掉解压失败时泄漏临时目录。
- 直传内存（#150）：`SiteCollector.collect` 改为只留元数据（`HashedFile`：path / key / size / contentType / sourceURL），每个文件读入、算 key、随即释放；查缺之后由 `DirectUploadRun.uploadBucket` 按桶 `SiteCollector.load` 现读现传（重试会重读），读回时复核 key，哈希后被改写的文件抛 `changedDuringUpload`、不提交。`uploadAssets` 请求体手工拼成一份 `Data`（不再经 `base64EncodedString` + `JSONEncoder` 多驻留两份 1.33×）。峰值内存从「整站 + 3 桶 × 3.7×」降到「3 桶 × 2.3×」。不使用内存映射（用户目录可能被原地截断 → SIGBUS）。基准 `upload_prep_ms=13.290`、`peak_rss_mb=176.672`。
- 直传（#148）：桶上传改走独立 URLSession（空闲 120s / 整请求 30min；读请求仍 15s / 30s）——原先共用的「整请求 30s」在 14 Mbps 以下的上行必然超时。`DirectUploadRun` 对桶上传做最多 5 次尝试（退避 1/2/4/8s，对齐 wrangler `MAX_UPLOAD_ATTEMPTS`），上传端点 401 或错误码 8000013 时重取上传 JWT（每桶至多一次，不计失败次数）；4xx 与取消不重试。`PagesOperations.uploadRetry` 供测试注入零等待。
- Widget（#147）：快照只在身份变化或到达重载节流点时写盘。原先比较的是含 `refreshedAt` 的完整快照，每轮轮询（60s / 10s / 5s）都重写一次文件；重载时机不变。
- 界面（#136）：新建项目的生产部署加确认对话框（对齐上传路径）；状态栏 tooltip 与菜单行 / 状态栏按钮的无障碍标签；摘要与状态词的本地化投影收进 AppHealth。
- 文档（#133）：新增英文 README：social card、双主题截图、安装与 token 指引、最常用构建命令；细节链接到 CONTRIBUTING / ARCHITECTURE / SECURITY。
- 新增 `scripts/render-screenshots.sh`（#132）：用合成数据离屏渲染菜单 / 详情（浅色、深色）截图与 1280×640 social card，输出到 `docs/images/`。
- 本地化（#135）：全部界面文案英文化（String Catalog key=英文），zh-Hans 以 xcstrings 提供；ja / zh-Hant 不提供，系统语言不匹配时回退 en。Package.swift 增加 defaultLocalization 与 resources；app/widget target 的 xcstrings 由 Xcode 同步组自动收编。
- 发版流程：release notes 取自 `CHANGELOG.md` 的版本小节（新增 `scripts/release-notes.sh`，缺小节则 `package-release.sh --publish` 与 release workflow 都拒绝）；只有带 `-` 后缀的版本才标 prerelease，标题不再带 "beta"；`CHANGELOG.md` 改为面向用户的英文格式，原内容移到本文件；新增 `docs/RELEASING.md`。
- 开源准备（#121）：新增 `CONTRIBUTING.md`、`docs/ARCHITECTURE.md`、`AGENTS.md`、`SECURITY.md`、`CODE_OF_CONDUCT.md`、issue / PR 模板与 `.editorconfig`。
- 开发体验（#120）：Debug 构建使用独立身份（bundle id `com.flarebar.app.dev`、独立的偏好 suite / Keychain service / App Group），不再读写已安装正式版的 token 与偏好；正式版标识符不变。新增 `Configuration/Local.xcconfig`（gitignore）放本机签名 team；`swift run FlareBar` 改为明确报错并提示用 `make-app.sh`；性能基准入口由 `autoresearch.sh` 改名为 `scripts/bench.sh`。
- 首跑引导（#116）：没有已保存 token 时启动后自动弹出面板；录入表单提供「只读」与「可部署（Pages Edit）」两个 token 模板链接，并说明 token 只存 Keychain、只发给 api.cloudflare.com；「token 有效但没有可访问账号」改为红字报错并保留输入；Keychain 写入失败不再被报成「token 无效」；没有可用账号时拖入文件夹不再被静默接受；通知开关关闭时不再弹系统授权；设置「关于」增加仓库与反馈链接，版本号不再兜底成 0.3.0；token 输入框回车即提交。
- 修复（#118）：启动恢复窗口的误导——`/accounts` 校验返回之前（开机自启、慢网时可达十几秒），已配置的用户不再看到「尚未录入 Cloudflare token」表单和凭据阻断的灰色图标，改为显示「正在恢复已保存的账号…」。`AccountStore` 新增 `isRestoring` / `beginRestore()`，`credentialsBlocked` 在恢复期间为 false。
- CI（#119）：新增 `ci.yml`，PR 与 main 推送自动跑构建、单元测试、发版脚本测试与无签名 .app 编译检查；runner 按仓库可见性选择（私有用自托管，公开后用 GitHub-hosted macos-26）；action 钉到 commit SHA 并由 Dependabot 维护；publish job 走 `release` environment。
- 开源准备（#113）：添加 MIT `LICENSE`、`ACKNOWLEDGEMENTS.md`（BLAKE3 / wrangler / Hinnant 日期算法致谢与 Cloudflare 商标声明）；Info.plist 增加版权字符串；设置「关于」增加与 Cloudflare 无隶属关系的声明。
- 开源准备（#112）：测试夹具与测试里的 account ID 全部换成合成数据；删除 `phase0/raw` 与 `smoke-findings.md`，API 笔记脱敏后移到 `docs/cloudflare-pages-api-notes.md`（章节号不变，注释里的「Phase 0 §N」继续有效）。
- 架构（#111）：会话 `close` 收起已结束的上传终态横幅，换项目只收起不属于目标项目的终态横幅（关面板期间结束的上传，重开本项目结果仍在；进行中的上传不取消）；部署行展开 id 收进 `ProjectSession`，每次 open / close 复位（同值再选会清日志缓存，保留展开会卡在加载中），不再放在详情视图 `@State`。
- 架构（#96）：mutate / rollback / deploy 失败由 Core 结算 `PagesOperationError.landed`（与 `DeploymentStore.perform` 是否写入 `actionError`、直传是否已落失败横幅同一处）。`PagesOperationError` 改为 `kind + landed` 结构体，相等与 `catch PagesOperationError.busy` 模式只比 `kind`。AppModel 的 confirmRollback / retry / startUpload 收成「未落点才弹 alert」（busy / 确认闸门仍静默）；新建首发单独走表单落点（表单开着落 `createError`）。删除 `ProjectSession.needsModalActionAlert` 与 `UploadStore.describe(Error)` 转发。可见变化：新建项目首发上传失败只显示失败横幅，不再叠加 alert。
- 架构（#95）：`CloudflareError` 收窄为传输/凭据（含显式 `.opaque`，取代 `.api(status:-1)`）。新建项目业务错误（`projectNameTaken` / `projectNameInvalid` / `pagesEditRequired`）改由 `PagesOperations.createPagesProject` 映射到 `PagesOperationError`；传输层只认 HTTP status/code。用户可见文案不变。
- 架构（#97）：账号范围查询收进 FlareCore `AccountScope`（`visible(filter:)` / `usable` / `defaultForCreate(filter:)` / `resolvedFilter`）。`AccountStore.onRevoked` 在撤销与 restore 提交后回落指向已消失账号的 filter；AppModel 不再在 revoke / start / waitUntilRestored 手动 `sanitizeAccountFilter`。菜单列表与新建表单改走投影。
- 架构（#98）：偏好变更副作用收进 FlareCore。`PreferenceEffects.effects(old:new:)` 把热键 / 通知授权 / 登录项 diff 成效果列表；`PreferencesController.update` 持久化后发 `onChanged(old, new)`，由 AppDelegate adapter 翻译。登录项失败文案走 `ErrorPresentation.loginItemFailure`（不外泄系统错误描述），SMAppService 真值仍写回偏好；设置页开关先静默对齐系统真值再写用户意图，偏好与系统漂移时拨动仍会生效。设置页 Binding 只调 `update`。
- 架构（#99）：菜单列表贴合/定高滚动收进 FlareCore `MenuListLayout.mode(accountCount:projectCounts:)`（`.hug` / `.scroll(height:)`）。账号标题 21、项目行 23、空账号 56 与 420 阈值随函数迁出 `ProjectListSection`；View 只 switch。数值与原启发式相同。
- 架构（#93）：应用健康状态投影收进 FlareCore。`AppHealth.status(accounts:projects:)` 拥有凭据阻断规则（无 token / 全部失效 → `HealthStatus.blocked` 灰点），否则沿用 `ProjectStore.worstStatus`。`FlareMark.statusImage` 改接 `HealthStatus`，NSColor 映射留在 FlareMark。`DeploymentTimeline` / `HealthStatus` / `WorstStatus` 从 `Models.swift` 迁到 `DeploymentPresentation.swift`。
- 架构（#94）：Widget 读取侧收进 FlareWidgetShared。`WidgetDeploymentStatus` 提供 `label`/`tint`（语义色，非 SwiftUI Color）；删除 `ProjectWidgetContent.noProduction`（无生产走 `.status` + `project.status == .none`）；`timelinePlan(at:)` 取代 `WidgetTimeline.plan`；`WidgetSnapshotStore.loadDefault()` 取代 Widget target 私有 `WidgetSnapshotSource`。View 只做布局与 Color 映射。
- 架构（#91）：`TokenStore.allCredentials()` 升为协议要求（保留 extension 逐条默认实现），`AccountStore` 经存在型动态分派到 `KeychainTokenStore` 的单次批量 `SecItemCopyMatching`；`accountIndexKey` 收为 internal。
- 架构（#75）：「新建项目并首发」工作流收进 FlareCore。`PagesOperations.createAndDeploy` 负责名称校验、凭据/忙碌闸门、创建入账本、stage、确认生产 deploy（`intent: .environment(.production)`，以账本生产分支为准）；`onProjectCreated` 在创建成功、扫描之前通知 UI 选中新项目。`AppModel.confirmCreateProject` 只保留表单态与错误落点（表单内 `createError` / 已切走后 alert；`CancellationError` 静默）。扫描失败仍只落新项目拖放区 `draftError` 并返回 `nil`；创建后 stage 遇 busy 等非扫描错误仍抛出；创建期间撤销 / 重录账号抛 `noToken`，不回调、不入账本、不上传。`createPagesProject` 收为 internal。
- 内部重构（#77）：项目会话单源。FlareCore 新增 `ProjectSession`（`open` / `close` / `switchEnvironment` / `invalidateAccount`），拥有未确认 draft、待确认回滚、重试目标与 selection 的离开不变量；同项目重开不丢 draft。回滚确认与重试确认互斥。关面板、回列表、换项目、撤销账号、外部意图回滚改为调会话接口。`DeploymentStore.select` 只管详情数据/代际并收为 internal，产品代码无法绕过会话直接换 selection。
- 架构（#80）：上传区呈现收进 FlareCore `UploadPresentation` 纯投影。`state` 以 `active → finished → draft → dropZone` 为唯一优先级；阶段句（准备中/上传中/提交部署…）、进度标题与分块行、拖放区提示、终态标题都在投影上。详情 `UploadSection` 只做 State → View，不改 stage / deploy / 取消语义。
- 内部重构（#76）：直传执行收进 `DirectUploadRun`——collect（detached 取消传播）、分桶并发上传、三步协议与 `UploadEvent`（collecting / progress / submitting）一处完成。`UploadStore` 退化为 phase / progress / draft + `begin → UploadSlot`（槽代际守卫取消钮、事件应用与终态结算，临时目录随 begin 接管、终态清理）；`PagesOperations.deploy` 不再编排 occupy / adopt / 九参数 `runUpload`，外层 deploy 任务取消经 `withTaskCancellationHandler` 传到后台执行，不再在取消后仍 `createDeployment`。`AssetBucketing` 收为 internal；`DirectUploadAPI` seam 保留。
- 架构（#92）：入站通知意图解析收进 FlareCore。`ExternalIntentRouter.resolve(actionIdentifier:payloadJSON:)` 承担 JSON 解码、版本守卫与 action→intent 映射（nil = 只唤起面板），与出站编码 `NotificationPayload.make` 同住一个 target，加字段 / 升版本只改一处；版本号单源 `NotificationPayload.currentVersion`。`AppDelegate.handleNotification` 只剩 dismiss 守卫（UN 语义，FlareCore 不 import UserNotifications，在 seam 之前短路）+「nil → 唤起面板，否则 routeExternal」；坏 JSON / 旧版本 / 回滚目标缺失等路径在 FlareCoreTests 可穷举，并补出站通知 → resolve 解码往返用例。
- 架构（#78）：失败部署日志拉取收进 FlareCore。`DeploymentStore.requestLogs(for:)` 负责资格（仅 `latestStage == failure`）、成功缓存命中跳过、在途去重（id + 日志代际 + 凭据快照）、`CredentialAttempt` 凭据快照、代际作废、401/读 403 经 `settle` 标失效；写 403 与网络错误只写行错误。AppModel 一行转发，UI 不再持 token / CloudflareAPI / `logsInFlight`。发起时日志代际与凭据快照同步捕获，`Task` 启动前切项目不把旧日志写入新面板；token 替换 / 再录后再展开发新请求，不卡在加载中。`loadLogs` 收为 internal 结算原语。
- 架构（#79）：「异步结果仍属于当前凭据才可提交」收进 `AccountStore`。`UsableCredential.available` 携带凭据快照 `CredentialAttempt`（token + 全局单调凭据代际），`attempt(for:)` / `isCurrent` / `settle` 判定替换、撤销、重录（含相同 token 再录、撤销后同 token 再录）；轮询、详情 / 预取 / 日志、回滚解析、新建项目入账本、外部意图都经此 seam，旧请求的成功不入账、401/403 不否定新凭据。`markInvalid` 收为 internal，产品路径只走 `settle`。
- 架构（#100）：持久化容器收敛到 FlareCore `AppStorageContainer`（suite = bundle id `com.flarebar.app`）。偏好 `UserDefaultsPreferenceStore(defaults:)`、Keychain 账号索引 `KeychainTokenStore(service:defaults:)`、翻页提示 `CloudflareClient(pageHintsDefaults:)` 都由调用方注入 `UserDefaults`：前两者默认取该容器，翻页提示默认 nil（只留进程内），AppModel 显式注入容器。`ProjectPageHints` 不再硬编码 `UserDefaults.standard`；删除 `persistPageHints: Bool` 与两处 `suiteName:` 初始化参数。打包 app 进程内 standard 与该 suite 是同一份 plist，已持久化的翻页提示无需迁移；测试改注入临时 suite，翻页提示接线用例不再串行。
- 测试（#81）：窄测试替身经 marker 协议 `CloudflareAPINarrowStub` 对未覆写端点抛 `unconfigured`，不再空列表伪装成功（`GatedRestoreAPI` 只实现 `/accounts`）；`CombinedAPI` 继承 `FakeAPI` 去掉七段转发。生产协议不变。
- 面板渲染提速：详情部署行的 `Link`/Copy `Button`/别名 `Link` 与菜单底部三个 link 按钮改为 `LinkText`/`ActionText`（纯 Text + 点击手势 + `openURL`；`accessibilityRepresentation` 恢复 Link/Button 角色供 VoiceOver，只进辅助树不参与渲染）。SwiftUI `Link`/`Button` 在 macOS 各自实例化 NSView 平台控件，惰性列表首帧每行 ~2ms。基准（同机背靠背两轮）：打开详情 63→44ms、切环境 39.7→23.1ms、popover 打开 43→39ms，UX 合计 216→175ms；详情列表行首渲染 23.6→12.5ms。
- 启动路径：Keychain 凭据读取改单次批量 `SecItemCopyMatching(kSecMatchLimitAll)`（N 账号 N 次 securityd XPC → 1 次；返回恒为索引 ∩ Keychain，索引外条目绝不恢复；批量整批失败回退逐条，保住部分成功语义），并移出主线程——`PollingEngine.start()` 经 `AccountStore.storedCredentialsOffMain()` 在后台线程读凭据，主线程先建状态栏；restore 与首轮 projects 预取共用同一份凭据、并发关系不变（基准内存 TokenStore 测不到此项，产品每次启动都走）。
- 架构（#58）：轮询启动握手收回 `PollingEngine`。`start(panelState:)` 同步读一次 Keychain、`Task.detached` 预取 projects、自持 restore 与循环 Task；`stop` 只取消循环；`waitUntilRestored` 暴露恢复完成。删除公开 `ProjectsPrefetch` / `prefetchProjects` / `run`。AppModel 不再持有 `pollingTask`/`restoreTask`。

- 架构（#60）：部署通知政策收进 FlareCore。`DeploymentNoticeCenter` 自持账号基线、每项目上次 canonical、本机直传抑制 id；`ingest` 覆盖轮询生产成功/失败转变，`handle` 覆盖直传终态。投递经 `DeploymentNoticeDelivery`（FlareBar UN adapter 首次 post 前懒授权；测试用 recording）。冷启动不刷历史、回滚（更旧 `createdOn`）不报完成、直传 idle→success 不双发。`ProjectStore.replace` 仅真正写列表时回调；`PollingEngine` 不引用通知 module。
- 架构（#59）：错误呈现收进 FlareCore `ErrorPresentation`。轮询横幅 `banner(_:slot:)`（菜单 401/403 让位引导、详情仍显示 `userMessage`；限流为自动恢复句；`.api(status:-1)` 为横幅兜底），操作句 `action` 永非 nil。非 CF 包装为不透明 `.api(status:-1)` 并经 `"error"` 日志只记类型名，UI 不再出现 `String(describing:)`。

- Token 录入引导收进 FlareCore：`TokenOnboarding.snapshot` 为唯一装配；401/403 写入账号旁路 `credentialFailure`，不再用文案前缀或 `projects.lastError` 猜引导（#57）。
- 内部重构（无行为变化）：详情读取尝试代际收回 `DeploymentStore`。`loadDetail` / `prefetch` 改为接收 `@Sendable` fetch 并返回结算 Task，由 store 先记代际、再立刻在后台发出请求；不再公开 `detailAttempt` / `prefetchAttempt`（#49）。
- 内部重构（#50）：回滚解析与执行合一。`PagesOperations.rollback(request:confirmed:)` 成为回滚唯一入口——`confirmed == false` 解析出确认框要展示的 (project, target)（零副作用），`confirmed == true` 在变更锁内一次完成 live canonical 校验与 POST；确认路径不再整体二次解析（通知回滚确认由「先 resolve 再 mutate」最多 4 GET 收敛为 2 GET + 1 POST）。`RollbackResolver` / `RollbackError` 删除，错误并入 `PagesOperationError`（新增 `targetUnavailable` / `cloudflare`）；`deploy` / `mutate` 的 `accountID` 收为必填（生产调用方本就全部传非空），`.ambiguousProject` 与跨账号同名歧义路径删除。
- 内部重构（#53）：外部意图（Widget 深链 / 通知）收进 FlareCore。新增 `ExternalIntentRouter.handle(.openProject / .rollback)`——代际、等待恢复、凭据判定、网络、入账本都在 seam 之后，AppModel 只把结果翻译成 alert / openSettings / selectProject；`openProject` 与通知回滚两段 45 行孪生状态机删除，连点、冷启动深链、失效后深链的竞态可用 FakeAPI 测试。新增 `AccountStore.usableCredential(for:)`「可用凭据」查询单源（凭据或 无账号/失效/无 token 三类原因），轮询、变更编排、入口路由的 9 处手写谓词收敛（#10 不受影响：不合并撤销/失效级联）。
- 内部重构（#51）：直传编排合一。`PagesOperations` 新增 `stage(urls:accountID:project:)`（只扫一次，解压目录归 Draft 生命周期）与 `deploy(draft:intent:confirmed:)`（消费 Draft，内部完成账本解析→确认闸门→占槽→上传→清理）两个入口；拖入、资产选择、新建首发（#34）共用同一条 stage + deploy 链。`UploadStore.start` 旁路编排（生产零调用、测试独走的路径）删除，store 收成可观察状态 + cancel/dismiss；`pendingDropURLs`（只为二次扫描绕路存在）删除；`await deploy` 取代测试里的 10ms 轮询。
- 内部重构（#54）：Widget 快照管线合一。新增 FlareCore `WidgetSnapshotService.publish(accounts:projects:)`——投影、去 refreshedAt 的身份比较、写盘、重载决策（身份变化立即刷 / 超过节流才刷）一处编排；App 侧 Publisher 只剩「观察 store 变化 → publish → reload」。过期阈值 / 重载节流 / 时间线策略间隔收进 FlareWidgetShared `WidgetSnapshotPolicy` 单源（原来 300s 在 isStale 与 Provider 两处硬编码），Provider 时间线条目与下次请求时刻由纯函数 `WidgetTimeline.plan` 决策（可测）。投影收为服务内部细节。
- 轮询解码缓存：响应字节与上次相同（memcmp）直接复用解码结果——JSONDecoder 确定性解码下语义不变，网络照发、服务端数据仍是唯一权威。关闭档每轮轮询进程 CPU 15.9→3ms；projects 分页、deployments、构建日志三个读端点受益。
- ISO8601 时间手工快速解析（固定形状 "YYYY-MM-DDTHH:MM:SS[.f]Z" 且 1583 年起——格里历与 ICU 同历法；更早年份、offset 时区、越界滚入等其余形状原样走 FormatStyle 兜底，成败与数值同拍），取代逐日期建 ISO8601FormatStyle，首轮全量 projects 解码随之提速。
- 翻页提示跨启动持久化：冷启动原本只能「先发第 1 页、看 total_pages 再发其余」（两个串行往返），现在重启后首轮就按上次页数并发发齐。提示陈旧安全（推测页按本轮 total_pages 丢弃、页数增加补拉、页 1 权威）；只在成功轮持久化——失败轮仍回试探不放大限流风险，成功轮页数缩到 1 也持久化（冷启动收敛到只发第 1 页）。基准冷启动 50→25ms，请求数不变。
- 基准（3 账号×40 项目、每请求 20ms）：冷启动到出数据 50→24ms，打开详情 71→53ms，切环境 54→37ms，面板关闭档每轮 CPU 15.9→3ms，UX 合计 268→189ms。
- 修复站点内符号链接的收集语义（高危）：指向站内文件的软链曾因解析路径撞车误报「路径冲突」拒传整站；指向站外的软链曾把目标绝对路径按字符数截断成垃圾相对路径（实测 `outside.txt` → `de.txt`）静默发布。现在软链一律按链接自身名字收录，解析 URL 只用于判目录与读内容（对齐 wrangler）。
- 修复启动恢复与录入/撤销的竞态：`AccountStore.restore` 完成时不再整体覆盖账本——等待期间录入的账号不再消失，等待期间撤销的账号（连同内存 token 副本）不再复活，等待期间对同一账号重录的新 token 不再被旧值覆盖（旧值会让轮询 401 把新 token 误标失效）。
- 直传进度：同内容文件（同 key）去重后进度基数按去重集合计，重复副本不再让进度条卡在半程；全 0 字节站点按桶完成度显示满格。
- 上传取消竞态收口：`UploadStore.start` 的 task 同步落位（取消不再可能打空）；`deploy` 取消时抛 `CancellationError` 本身，新建项目流程不再为取消弹「已取消」alert；用户主动取消不再发系统通知。
- 未确认的上传草稿随面板/项目切换、关面板、撤销账号作废，不再跨项目残留。
- 失败日志尾部：标题行数与实际渲染行数一致（均为 40 行）。
- 轮询退出瞬间不再把任务取消误记为「网络不可达」；失败部署日志快速展开/收起不再重复打日志端点。
- 重构栈 review 修复（#50/#51/#53/#54）：菜单回滚在面板缓存无 canonical（nil 期望）时，确认后同样读 live canonical 比对，服务端已有生产部署即拒绝、不 POST（#12）；拖入 zip 后因缺 token / 项目已删导致部署失败时，草稿解压目录一并清理不再泄漏；直传确认闸门按账本里的最新生产分支判定（拖入后控制台改了生产分支仍会要求确认，#8/#17）；拖放区扫描错误恢复中文文案（不再显示 `functionsDirectory` 等枚举名），新建项目首发的扫描失败只在新项目拖放区提示、不再重复弹窗；失效账号的 Widget 深链 / 通知 / 变更按记录的失效原因提示（读 403 → 缺权限，401 → 过期），通知回滚遇 401/403 与深链一样标失效并引导设置页；深链 / 通知解析在途期间撤销或重录 token，旧 token 的结果不写回账本、不误标新 token；新建项目账号候选与默认账号共用 `AccountStore.usableAccounts`。
- #47/#48 review 修复：翻页提示持久化只记成功轮——失败轮降到 1 的推测量不再随其他账号的写盘漏进跨启动提示，「失败轮 1 → 成功轮 1」也会落盘（冷启动收敛到只发第 1 页）；解码缓存满载时同键覆盖不再顺带清空全部条目；切换项目 / 撤销账号时拖放区扫描错误（红字）一并作废，不再残留到别的项目面板；整轮轮询都被取消（退出瞬间）时保留上一轮的全局错误提示，不再抹成「正常」；upsert-hashes 按资产顺序提交（不再依赖 Set 的随机顺序）。

## 0.5.2 — 2026-10-13

- 网络并发：轮询各账号 projects 并发拉取，翻页按上轮 total_pages 同时发各页（结果仍以本轮 total_pages 为准）；启动时 `/accounts` 恢复校验与首轮 projects 并发；同一 token 覆盖多账号只校验一次。基准（3 账号×40 项目、每请求 20ms）：冷启动到出数据 333→46ms，轮询一轮 346→32ms。
- 详情面板：选项目/切环境只拉详情、不再连带翻全部账号的项目列表（请求数 -17%）；请求先于面板构建发出；打开项目时预取另一环境，切 Production/Preview 先显示缓存再刷新。打开详情 417→49ms，切环境 406→34ms。
- 项目多时 popover 不再超出屏幕：列表超过约 420pt 才进滚动区（120 个项目时高度 2878→607pt），少量项目仍贴合内容。
- 轮询数据不变时不再触发界面重建（项目/部署列表相等不写）；popover 头部刷新时间与列表、图标拆成独立视图；详情部署行改惰性加载，重试确认对话框从每行一个改为全局一个。
- 解码提速：显式 CodingKeys 取代 convertFromSnakeCase，翻页结果串行解码避免争用；面板关闭时每轮轮询 CPU 31→9ms。Widget 快照不再每轮读盘。
- 轮询在途时撤销账号或重新录入 token，旧结果不再写回（撤销账号的项目不会复活，旧 token 的 401 不会把新 token 标成失效）；限流/离线期间翻页回到每轮只试第 1 页。

## 0.5.1 — 2026-10-12

- 直传上传前处理提速约 300 倍（30MB/400 文件站点 7.7s → 24ms）：BLAKE3 重写（零分配、4 lane SIMD、大文件多核树哈希），资产 key 只算一次，读盘+哈希多核并行，目录扫描免逐项 realpath。

## 0.5.0 — 2026-10-12

- 删除本地 MCP。agent 侧请用 wrangler（`wrangler pages deploy` / `deployment list`）。启动时 best-effort 删除 `~/Library/Application Support/FlareBar/` 下 `mcp.sock`、`mcp-pairing.json`、`mcp-adapter.json`。
- 写操作（Deploy / Rollback / Retry / 拖入新建项目）收到 403 时提示把 Cloudflare Pages 权限从 Read 改为 Edit（#38）。
- 新 logo（#20）：菜单栏图标由纯色圆点改为火焰标，火焰随菜单栏深浅自适应，内芯颜色 = 部署状态（绿/橙/红/灰）；面板头部同步。新增 App 图标（`Assets.xcassets/AppIcon`），由 `scripts/render-app-icon.sh` 从同一份几何（`FlareMark.swift`）生成。
