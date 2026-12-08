# FEATURE_MAPPING.md — 接口 ↔ FEATURE_INVENTORY 对应表（Phase 1 接口层）

- **基准**：`~/workspace/goals/sideone-merged-lc-ss-app/refactor/phase0/FEATURE_INVENTORY.md`（190 项，全部 Pending）。
- **决策**：Bundle ID `com.livestore.app`；回环通用接口、不硬编码具体回环工具；网络不做 Native、只走回环；最低 iOS 17.5。
- **归属说明**：§9 Data 与 §10 Shell 的行归属到 Core / App（另一 agent 负责），本表注明归属，不由本接口层实现；其中与本层有交集的行同时列出本层接口。
- **状态**：Phase 3 完成后 Runtime/Container 行部分 Implemented / In Progress，其余 Pending（只有真机验证过的才能标 Verified，现在没有）。
- **接口文件位置**：`~/workspace/LiveStore-unified/` 下的 `Services/`、`Network/`、`Runtime/`、`Signing/`、`Automation/`、`Features/`。

| 接口名 | 对应功能行 | 负责模块 | 状态 |
|---|---|---|---|
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · Apple ID 登录（密码 + 双重验证，含受信任设备/电话验证码） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 会话获取 / 刷新 / 异常恢复 | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 团队选择 / 切换 / 当前团队解析 | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 登出 / 停用当前账号与团队 | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 账号状态行（名称/团队/邮箱/类型）与账号验证提示 | Signing | Pending |
| CertificateService.generateCertificate | FEATURE_INVENTORY §1 Signing · 证书生成（向 Apple 申请开发证书） | Signing | Pending |
| CertificateService.listCertificates | FEATURE_INVENTORY §1 Signing · 证书列表 / 查询（门户 + 本地） | Signing | Pending |
| CertificateService.importCertificate + CertificateStore.saveCertificate + SigningEngine.importCertificate | FEATURE_INVENTORY §1 Signing · 证书导入（.p12 解析 / 保存 / 设为活动证书） | Signing | Pending |
| CertificateService.exportCertificate | FEATURE_INVENTORY §1 Signing · 证书导出（.p12 导出 / 导出对话） | Signing | Pending |
| CertificateService（deleteCertificate / setActiveCertificate / listSignableCertificates） | FEATURE_INVENTORY §1 Signing · 证书详情 / 删除 / 设为活动 / 可签名证书列表 | Signing | Pending |
| CertificateService.revokeCertificate | FEATURE_INVENTORY §1 Signing · 证书吊销（门户吊销 + 本地吊销确认） | Signing | Pending |
| CertificateService.nextCertificateExpiry + DashboardStore | FEATURE_INVENTORY §1 Signing · 证书有效期跟踪 / 到期警告通知 / 首页到期横幅 | Signing | Pending |
| SigningEngine.validateCertificate | FEATURE_INVENTORY §1 Signing · 代码签名验证（安装前校验证书/描述文件是否过期） | Signing | Pending |
| SigningEngine.validateCertificate（OCSP 校验归入实现） | FEATURE_INVENTORY §1 Signing · OCSP / 吊销在线校验（WWDR 中间证书、直接 OCSP 查询） | Signing | Pending |
| SigningEngine.validateCertificate（存疑 D-1：容差位置未证实） | FEATURE_INVENTORY §1 Signing · [FORK] 证书验证容差（过期/吊销判断放宽） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · Provisioning Profile 获取 / 创建 / 更新 / 下载 / 删除（门户） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · Profile 本地管理 / 按 Bundle ID 分配 / stale 分配清理 | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · App ID 查询 / 创建 / 更新 / 删除（门户，含 10 个/7 天上限的复用逻辑） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 设备注册 / 更新 / 禁用 / 删除（门户） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · App Group 查询 / 创建 / 更新 / 分配 / 删除（门户） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 认证设备（受信任设备）查询 / 移除 | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · 账号导入 / 导出（含 ADI 重置） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · Anisette 数据获取（远程服务器 / 本地设备） | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · Anisette 服务器列表管理 / 远程同步 / 每日同步 / 失败重试同步 | Signing | Pending |
| SigningCenterStore（服务协议待 Phase 2：账号/团队/门户类服务） | FEATURE_INVENTORY §1 Signing · Anisette 配置导入 / 导出 / 重置（文件） | Signing | Pending |
| SideSignServiceProvider（SPI）+ SigningEngine | FEATURE_INVENTORY §1 Signing · SideSign 自定义配置（签名参数） | Signing | Pending |
| RefreshService.refresh + RefreshCenterStore | FEATURE_INVENTORY §2 Refresh · 单应用刷新（重签 + 重装） | Refresh | Pending |
| RefreshService.refreshAll + RefreshCenterStore | FEATURE_INVENTORY §2 Refresh · 全部应用刷新 | Refresh | Pending |
| BackgroundTaskService + RefreshService.refreshAll | FEATURE_INVENTORY §2 Refresh · 后台刷新（Background Fetch / 后台任务内刷新全部应用） | Refresh | Pending |
| RefreshCenterStore（开关由 Configuration 承载） | FEATURE_INVENTORY §2 Refresh · 后台刷新开关 / 禁用空闲超时 | Refresh | Pending |
| RefreshCenterStore（历史读写由 Core DatabaseStack 承载） | FEATURE_INVENTORY §2 Refresh · [FORK] 刷新记录（每次刷新记方法/结果/时间，Core Data） | Refresh | Pending |
| AppLibraryStore（lastRefreshAt / lastRefreshMethod）+ RefreshCenterStore | FEATURE_INVENTORY §2 Refresh · [FORK] My Apps 顶部刷新历史头（上次刷新 · 方式 · 时间，可点开历史） | Refresh | Pending |
| RefreshCenterStore（步骤由 Core TaskManager 上报） | FEATURE_INVENTORY §2 Refresh · [FORK] 单步进卡片（每任务一张嵌入式进度卡，下载 4 步 / 刷新 4 步 / 跳转 6 步） | Refresh | Pending |
| RefreshService（状态机语义由 Core TaskManager 承载） | FEATURE_INVENTORY §2 Refresh · 刷新状态机（prepare → network → download → sign → install → verify → done，含超时） | Refresh | Pending |
| HealthCheckService.evaluateOverallHealth | FEATURE_INVENTORY §2 Refresh · [FORK] 四核健康 verdict（net / vpn / ping / pairing 为核心，ipsec 仅在适用时计入，DDI/JIT 不计入） | Refresh | Pending |
| HealthCheckService + RefreshCenterStore.runHealthCheck | FEATURE_INVENTORY §2 Refresh · 健康检查页（网络/VPN/IPSec/Ping/配对/DDI 六项状态 + isReady 带重试的 UDID 握手） | Refresh | Pending |
| RefreshService（RefreshMethod.silentCellular）+ LoopbackProvider | FEATURE_INVENTORY §2 Refresh · [FORK] 静默蜂窝刷新（不经 Shortcuts 跳转，直接在应用内完成蜂窝刷新） | Refresh | Pending |
| LoopbackProvider.overridePeerIP + isLoopbackReady | FEATURE_INVENTORY §2 Refresh · [FORK] override 直连刷新（Connection Config 中设置对端 IP，仅探该 IP 可达即直连，跳过数据开关） | Refresh | Pending |
| LoopbackProviderManager + LoopbackProvider | FEATURE_INVENTORY §2 Refresh · [FORK] 缓存优先对端选择（有缓存先探缓存 IP，冷启动/模式变化才全量推导） | Refresh | Pending |
| LoopbackProvider.excludedPeerIPs | FEATURE_INVENTORY §2 Refresh · [FORK] 排除对端 IP 列表（单个 IP + CIDR，仅 IPv4，自动发现时跳过，override 不受影响） | Refresh | Pending |
| RefreshService（RefreshMethod.intentCellular）+ AutomationService | FEATURE_INVENTORY §2 Refresh · [FORK] 内置 Cellular Refresh（经 TurnOffData / TurnOnData 快捷指令开关蜂窝数据） | Refresh | Pending |
| AutomationService.performShortcutAction + RefreshService（四步 Begin/Continue/Finish 的 Intent 实体留 Phase 5） | FEATURE_INVENTORY §2 Refresh · [FORK] 四步蜂窝续签工作流（Begin / Continue / Finish + Step，锁屏可用） | Refresh | Pending |
| AutomationService + BackgroundTaskService（06:00 触发器在 Shortcuts 侧，不在 App 内） | FEATURE_INVENTORY §2 Refresh · [FORK] 06:00 自动化（锁屏定时自动续签） | Refresh | Pending |
| RefreshCenterStore（开关由 Configuration 承载） | FEATURE_INVENTORY §2 Refresh · 续签通知设置（开关 + 通知方式选择） | Refresh | Pending |
| AutomationService.handleDeepLink | FEATURE_INVENTORY §2 Refresh · [FORK] 通知点按（点续签通知打开应用内 SideStore 界面） | Refresh | Pending |
| RefreshService.refreshStatus / cancelRefresh | FEATURE_INVENTORY §2 Refresh · 刷新进度查询 / 取消 / 任务分组 | Refresh | Pending |
| RefreshService（有界重试归入实现） | FEATURE_INVENTORY §2 Refresh · 安装描述文件有界重试（仅 device socket io failed，最多 3 次） | Refresh | Pending |
| RefreshService + Core UnifiedLogger | FEATURE_INVENTORY §2 Refresh · 刷新失败处理 / 错误映射与日志 | Refresh | Pending |
| RefreshService（RefreshMethod.autoRefresh）+ AutomationService | FEATURE_INVENTORY §2 Refresh · [FORK] LC 自动续签（打开 LC 时按间隔自动刷新，蜂窝需数据开关时跳过并提示） | Refresh | Pending |
| NetworkProvider.connect / disconnect + NetworkCenterStore | FEATURE_INVENTORY §3 Network · Minimuxer 启动 / 停止 / 重启 / 配对数据重初始化 | Network | Pending |
| DeviceService.checkDeviceReady / fetchUDID | FEATURE_INVENTORY §3 Network · 设备就绪检测（Lockdown 会话：UDID 握手、网络检查、DDI 挂载检查） | Network | Pending |
| LoopbackProviderManager + NetworkCenterStore | FEATURE_INVENTORY §3 Network · 连接模式判定 / 连接配置绑定（LocalVPN / USB / 无线） | Network | Pending |
| HealthCheckService（HealthCheckItem.ddi，展示项）+ NetworkCenterStore | FEATURE_INVENTORY §3 Network · DDI（开发者磁盘映像）挂载 / 挂载状态查询 | Network | Pending |
| NetworkProvider.execute | FEATURE_INVENTORY §3 Network · AFC 文件传输：发送 IPA / 应用包 / 安装 / 删除应用 / 清容器 | Network | Pending |
| NetworkProvider.execute | FEATURE_INVENTORY §3 Network · 描述文件批量注入 / 单个注入 / 删除 / 导出 | Network | Pending |
| NetworkProvider.execute | FEATURE_INVENTORY §3 Network · 设备调试：debugApp / attach debugger | Network | Pending |
| DeviceService.pairingStatus + NetworkCenterStore | FEATURE_INVENTORY §3 Network · 配对文件解析 / 保存 / 导入 / 删除 / 全部重置 / 元数据 | Network | Pending |
| DeviceService + NetworkCenterStore | FEATURE_INVENTORY §3 Network · 配对文件导出（分享 / 对话） | Network | Pending |
| NetworkProvider + NetworkCenterStore | FEATURE_INVENTORY §3 Network · 无线配对（Bonjour 广播 + 配对触发） | Network | Pending |
| NetworkProvider + NetworkCenterStore | FEATURE_INVENTORY §3 Network · 网络发现 mDNS（Bonjour 扫描设备服务） | Network | Pending |
| NetworkCenterStore | FEATURE_INVENTORY §3 Network · 本地网络权限检查 | Network | Pending |
| LoopbackProvider + NetworkCenterStore | FEATURE_INVENTORY §3 Network · 连接配置页（对端 IP / 远端服务器 / WireGuard / 是否用本地 VPN） | Network | Pending |
| LoopbackProvider.isLoopbackReady | FEATURE_INVENTORY §3 Network · 设备端点探测 / 网络接口扫描 / 网络变化监听 | Network | Pending |
| NetworkProvider（设备网关后端） | FEATURE_INVENTORY §3 Network · usbmuxd 代理服务器 / EMProxy（设备网关） | Network | Pending |
| NetworkProvider（注：D-7 tvOS 不迁移） | FEATURE_INVENTORY §3 Network · tvOS 配对网页上传 / 文件传输服务器 | Network | Pending |
| RuntimeManagerStoreImpl + RuntimeService.listGuests | FEATURE_INVENTORY §4 Container · Guest 列表（网格 / 列表、搜索、自定义排序） | Container | Implemented |
| InstallationService.install（InstallationTarget.guest）+ ContainerManagerStore.importGuestIPA | FEATURE_INVENTORY §4 Container · Guest 导入 IPA（文件选择 / URL 安装 / 解压 / 替换选项） | Container | Pending |
| RuntimeService（GuestApp / ContainerState） | FEATURE_INVENTORY §4 Container · Guest 模型（运行状态、签名状态、隐藏/锁定、语言） | Container | Implemented |
| ContainerServiceImpl | FEATURE_INVENTORY §4 Container · 多容器（容器创建 / 选择 / 切换，数据隔离） | Container | Implemented |
| ContainerManagerStore | FEATURE_INVENTORY §4 Container · Guest 设置页（每应用偏好：容器、签名、JIT 等） | Container | Pending |
| AppLibraryStore.resignApp + InstallationService | FEATURE_INVENTORY §4 Container · Guest 更新 / 重签（网格内重签） | Container | Pending |
| ContainerManagerStore.uninstallGuest | FEATURE_INVENTORY §4 Container · Guest 删除 / 卸载（可选择是否删除数据） | Container | Pending |
| ContainerManagerStore（隐藏/严格隐藏开关由 Configuration 承载） | FEATURE_INVENTORY §4 Container · 隐藏应用（隐藏 / 严格隐藏模式） | Container | Pending |
| ContainerManagerStore（锁定开关由 Configuration 承载） | FEATURE_INVENTORY §4 Container · 锁定应用 | Container | Pending |
| ContainerManagerStore + IPAService.exportSignedIPA | FEATURE_INVENTORY §4 Container · 分享 IPA / 保存图标 / 复制启动 URL / 打开数据文件夹 | Container | Pending |
| ContainerManagerStore | FEATURE_INVENTORY §4 Container · 创建 App Clip | Container | Pending |
| ContainerService | FEATURE_INVENTORY §4 Container · 多 LC 实例管理 | Container | Pending |
| ContainerServiceImpl.containerStorageSize | FEATURE_INVENTORY §4 Container · 数据管理 / 存储管理（容器占用、清理） | Container | Implemented |
| AppLibraryStore | FEATURE_INVENTORY §4 Container · 已安装应用列表（活动 / 非活动 / 可更新分组，Core Data） | Container | Pending |
| AppLibraryStore.activateApp / deactivateApp | FEATURE_INVENTORY §4 Container · 应用停用 / 重新激活 | Container | Pending |
| AppLibraryStore.deleteApp | FEATURE_INVENTORY §4 Container · 应用删除（含已停用应用删除） | Container | Pending |
| AppLibraryStore（备份/恢复服务协议待 Phase 2） | FEATURE_INVENTORY §4 Container · 应用备份 / 恢复（备份数据随重装恢复） | Container | Pending |
| AppLibraryStore.reinstallApp / resignApp | FEATURE_INVENTORY §4 Container · 应用重装 / 重新签名（reinstall / resign 入口） | Container | Pending |
| AppLibraryStore + SettingsStore.clearCache | FEATURE_INVENTORY §4 Container · 应用缓存清理 | Container | Pending |
| RuntimeServiceImpl.launchGuest（Wave L L1：经典重启动真实落地——`selected` 交接 + `LCSharedUtils.launchToGuestAppWithClassicMode` + C 入口 `LiveStoreRunGuestIfSelected`；多任务舞台路径等 L2） | FEATURE_INVENTORY §5 Runtime · Guest 启动：dlopen 可执行文件并跳入 main（经典单任务） | Runtime | Implemented |
| RuntimeService（实现层） | FEATURE_INVENTORY §5 Runtime · dyld 绕过验证（linkedit 检查绕过） | Runtime | Pending |
| MultitaskServiceImpl + MultitaskManager（舞台注册已实现；Wave L L2：LiveProcess appex 已嵌进 App 包，多任务引擎 AppSceneViewController / PiP / UIKit hooks 已 vendor；窗口宿主与 openAppOnStage 接线等 L3） | FEATURE_INVENTORY §5 Runtime · LiveProcess 宿主：插件进程启动 / 退出 / 状态（多任务后端） | Runtime | In Progress |
| MultitaskServiceImpl | FEATURE_INVENTORY §5 Runtime · 多任务模式（虚拟窗口 / 原生窗口、启动即多任务、最大化、单应用舞台） | Runtime | Implemented |
| FanQuickSwitchMachine + RuntimeManagerStoreImpl | FEATURE_INVENTORY §5 Runtime · [FORK] 三阶段风扇快速切换（A 按距离渐显+轻震动、B 上下选择松手打开、C 越过弧边重震动回 LC） | Runtime | Implemented |
| MultitaskManager + RuntimeManagerStoreImpl（Dock 视图在 Phase 7） | FEATURE_INVENTORY §5 Runtime · 多任务 Dock（边缘药丸 ↔ 完整 Dock 变形） | Runtime | In Progress |
| MultitaskService | FEATURE_INVENTORY §5 Runtime · 浮动窗口 / PiP（画中画、窗口大小手柄、状态栏管理） | Runtime | Pending |
| JITServiceImpl（内置 JIT 在 Phase 4，LC 变体在 Wave L） | FEATURE_INVENTORY §5 Runtime · JIT 启用方式选择（SideJITServer / StikDebug / StosDebug / 内置 / JITStreamer-EB） | Runtime | In Progress |
| RuntimeServiceImpl.launchGuest + JITServiceImpl（脚本/PID 启动在 Wave L） | FEATURE_INVENTORY §5 Runtime · JIT-less 启动（无 JIT 时以脚本/PID 方式启动） | Runtime | In Progress |
| JITServiceImpl.jitStatus（entitlement 检查在 Wave L） | FEATURE_INVENTORY §5 Runtime · JIT-less 诊断页（Bundle ID / Team ID / App Group 可达性） | Runtime | In Progress |
| TweakLoader 目标已建并嵌入（启动时加载在 Wave L） | FEATURE_INVENTORY §5 Runtime · TweakLoader：启动时加载 Tweaks 文件夹内 dylib | Runtime | In Progress |
| RuntimeService（实现层） | FEATURE_INVENTORY §5 Runtime · 注入 Tweaks 到 LC 自身（开发者模式） | Runtime | Pending |
| TweakLoader dylib（Wave L L1：Guest hooks 随启动核心 vendor 并编入 app target，C 入口已接线；`LCLoadTweaksToSelf` 键在新 App 不存在，设置入口等 Phase 7） | FEATURE_INVENTORY §5 Runtime · Guest hooks：NSBundle / NSFileManager / NSURLSession / NSUserDefaults / SecItem / IDFV / CydiaSubstrate 兼容 | Runtime | Implemented |
| CZFHostKeepAlive（宿主侧；Guest 模块签名在 Wave L） | FEATURE_INVENTORY §5 Runtime · [FORK] 保活（静默音频 + 后台任务 + 看门狗，防宿主被杀） | Runtime | Implemented |
| JITService（32 位模拟器选择归入 JIT 配置） | FEATURE_INVENTORY §5 Runtime · 32 位模拟器选择 | Runtime | Pending |
| RuntimeManagerStore | FEATURE_INVENTORY §5 Runtime · 实验性功能 / 开发者选项 | Runtime | Pending |
| DownloadHelper + LCDownloadStore | FEATURE_INVENTORY §5 Runtime · 下载（URL 下载、断点续传、暂停/恢复、后台会话） | Runtime | Implemented |
| DownloadCircleState（圆圈视图在 Phase 7） | FEATURE_INVENTORY §5 Runtime · [FORK] 下载圆圈（固定 44pt 可拖动圆形进度，可吸附边缘、展开为胶囊，位置持久化） | Runtime | Implemented |
| LCDownloadStore（安装 URL 历史在 Phase 7） | FEATURE_INVENTORY §5 Runtime · 下载记录管理 / 安装 URL 历史 | Runtime | In Progress |
| DownloadHelper.sourceInstallStates | FEATURE_INVENTORY §5 Runtime · 源内安装状态跟踪（源安装进度 phases） | Runtime | Implemented |
| RuntimeManagerStore | FEATURE_INVENTORY §5 Runtime · 网页打开（内置 WebView） | Runtime | Pending |
| RuntimeManagerStore | FEATURE_INVENTORY §5 Runtime · 帮助页 / 多任务引导 | Runtime | Pending |
| InstallationService（整条管线） | FEATURE_INVENTORY §5 Runtime · IPA 安装 pipeline（预检 → 下载 → 取描述文件 → 重签 → 发送 → 安装 → 验证） | Runtime | Pending |
| IPAService | FEATURE_INVENTORY §5 Runtime · IPA 解析 / 打包 / 导出已签名 IPA | Runtime | Pending |
| InstallationService + IPAService | FEATURE_INVENTORY §5 Runtime · 扩展处理（准备扩展 Bundle ID、移除扩展、自定义扩展） | Runtime | Pending |
| SigningOptions + InstallationService | FEATURE_INVENTORY §5 Runtime · Info.plist / Entitlements 自定义（安装时改写） | Runtime | Pending |
| SigningOptions.replaceAppIcon + InstallationService | FEATURE_INVENTORY §5 Runtime · 应用图标更换（安装时替换图标） | Runtime | Pending |
| InstallationService.record | FEATURE_INVENTORY §5 Runtime · 应用缓存 / 签名证书 / 重签元数据缓存 | Runtime | Pending |
| TweakLoader dylib（随 Guest 启动生效，启动本身在 Wave L） | FEATURE_INVENTORY §5 Runtime · TweakLoader guest 内后台任务 / 通知 / 文件选择器 | Runtime | In Progress |
| CertificateService.exportCertificate（注：S2——新导出不得写明文 pass.txt） | FEATURE_INVENTORY §5 Runtime · 证书导出到 Documents（LC 侧读取 certData / certPassword 写出 cert.p12 与 pass.txt） | Runtime | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 源列表 / 添加源 / 删除源 | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 源详情 / 源内应用浏览 | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 源抓取 / 刷新全部源 / 已知源更新 | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 应用详情页（介绍、截图、权限、版本） | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 应用更新检测 / 更新页（自动检查更新） | SourceManager | Pending |
| SourceManagerStore（注：D-4 新闻流不迁移，仅剩模型与 cell 残留） | FEATURE_INVENTORY §6 SourceManager · 新闻流（源新闻） | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 应用权限审查页（安装前展示权限清单） | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 应用截图浏览 / 预览 | SourceManager | Pending |
| SourceManagerStore | FEATURE_INVENTORY §6 SourceManager · 源图标 / 源安装提示 Toast | SourceManager | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 设置根页（账号/显示/应用刷新/使用说明/技术细节/Beta/高级/诊断/页脚分区） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 换应用图标（多套图标） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 禁用应用数量限制（10 个 App ID 上限提示开关） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · Beta 更新开关 | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 错误日志查看 / 错误详情 | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 控制台日志查看（TechyThings） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 操作日志开关（日志级别控制） | Settings | Pending |
| SettingsStore.clearCache | FEATURE_INVENTORY §7 Settings · 缓存管理页（查看/清理缓存） | Settings | Pending |
| SettingsStore + ContainerService | FEATURE_INVENTORY §7 Settings · 存储浏览器（目录浏览 / 文件查看） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 主题选择 | Settings | Pending |
| SettingsStore + SigningOptions | FEATURE_INVENTORY §7 Settings · 用户自定义（验证开关、Info.plist/AppID/扩展自定义、默认导入模式、IPA 优先） | Settings | Pending |
| SettingsStore + SigningCenterStore | FEATURE_INVENTORY §7 Settings · 开发者服务页（App ID / 证书 / 设备 / Profile / App Group 门户管理入口） | Settings | Pending |
| CertificateCenterStore | FEATURE_INVENTORY §7 Settings · 证书管理页（本地证书增删改查入口） | Settings | Pending |
| NetworkCenterStore | FEATURE_INVENTORY §7 Settings · 配对文件管理页（查看/编辑/删除/导入） | Settings | Pending |
| JITService + SettingsStore | FEATURE_INVENTORY §7 Settings · SideJITServer 配置页 | Settings | Pending |
| SettingsStore（备份/恢复引擎待定，不由 MigrationRunner 承载，见 D-12） | FEATURE_INVENTORY §7 Settings · 备份与恢复页（导出/导入加密备份） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 许可证页 | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 关于页 / 赞助头（Patreon） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · LiveStore 设置页（容器设置 + 签名设置两大默认展开分类，子分类为独立页） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · LC 子分类：证书 / 自动续签 / 多任务 / JIT / 外观 / 静默 / 存储 / 开发者 | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · LC 外观设置（动态颜色、深色图标、快捷图标描边） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · LC 静默切换应用 / 静默打开网页（不弹窗确认） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · LC 开发者开关（注入自身、启动忽略 JIT、退出保持选中、等待调试器、与 LiveProcess 共享私有数据、禁用看门狗） | Settings | Pending |
| MultitaskService + SettingsStore | FEATURE_INVENTORY §7 Settings · LC 多任务设置（模式、启动即多任务、最大化、单应用舞台、隐藏窗口栏、PiP 自动结束等） | Settings | Pending |
| SettingsStore + BackgroundTaskService | FEATURE_INVENTORY §7 Settings · LC 保活设置 / 保活日志 | Settings | Pending |
| CertificateCenterStore + SettingsStore | FEATURE_INVENTORY §7 Settings · LC 证书设置（证书导入/导出到 Documents、Team ID 检查） | Settings | Pending |
| AutomationService + SettingsStore | FEATURE_INVENTORY §7 Settings · 允许 Siri 刷新应用（Siri 快捷指令入口按钮） | Settings | Pending |
| SettingsStore | FEATURE_INVENTORY §7 Settings · 使用说明页（How it works） | Settings | Pending |
| AutomationService.performShortcutAction（ShortcutAction.refreshAll） | FEATURE_INVENTORY §8 Automation · 快捷指令：刷新全部应用（Refresh All Apps，含进度上报、前台可继续） | Automation | Pending |
| AutomationService.performShortcutAction（ShortcutAction.installIPA） | FEATURE_INVENTORY §8 Automation · 快捷指令：安装 IPA | Automation | Pending |
| AutomationService（四步 Begin；Intent 实体留 Phase 5） | FEATURE_INVENTORY §8 Automation · 快捷指令：开始蜂窝续签（四步工作流 Begin） | Automation | Pending |
| AutomationService（四步 Continue；Intent 实体留 Phase 5） | FEATURE_INVENTORY §8 Automation · 快捷指令：继续蜂窝续签（Continue，取 Step 的接续标识） | Automation | Pending |
| AutomationService（四步 Finish；Intent 实体留 Phase 5） | FEATURE_INVENTORY §8 Automation · 快捷指令：结束蜂窝续签（Finish） | Automation | Pending |
| AutomationService.performShortcutAction（ShortcutAction.refreshAll） | FEATURE_INVENTORY §8 Automation · 快捷指令：刷新全部应用（工作流版，供自动化调用） | Automation | Pending |
| AutomationService（Widget intent；实体留 Phase 5） | FEATURE_INVENTORY §8 Automation · Widget 刷新 intent（小组件内刷新） | Automation | Pending |
| AutomationService（Legacy Intent；实体留 Phase 5） | FEATURE_INVENTORY §8 Automation · Legacy Intent：RefreshAll（旧版 intentdefinition）+ ViewApp intent | Automation | Pending |
| ShortcutAction + AutomationService | FEATURE_INVENTORY §8 Automation · App Shortcuts 暴露（系统 Shortcuts 应用内可见的快捷方式） | Automation | Pending |
| BackgroundTaskService | FEATURE_INVENTORY §8 Automation · 后台音频保活服务（静默音频延长后台） | Automation | Pending |
| BackgroundTaskService | FEATURE_INVENTORY §8 Automation · 后台定位服务（定位延长后台） | Automation | Pending |
| BackgroundTaskService.beginExtendedBackgroundTask | FEATURE_INVENTORY §8 Automation · 扩展后台任务（beginBackgroundTask 延长刷新窗口） | Automation | Pending |
| BackgroundTaskService + CertificateService.nextCertificateExpiry | FEATURE_INVENTORY §8 Automation · 到期警告通知调度 | Automation | Pending |
| AutomationService.handleDeepLink | FEATURE_INVENTORY §8 Automation · 续签完成通知（蜂窝分支由程序在 pipeline 完成时发送） | Automation | Pending |
| AutomationService（前台展示策略归入 App 侧通知代理） | FEATURE_INVENTORY §8 Automation · 通知前台展示策略（willPresent） | Automation | Pending |
| Core DatabaseStack（归属 Core/App，在此注明） | FEATURE_INVENTORY §9 Data · Core Data 数据层（InstalledApp / Source / StoreApp / Team / AppID / NewsItem / RefreshAttempt 等 17+ 模型版本） | Data → Core | Cancelled |
| Core MigrationRunner（归属 Core/App，在此注明） | FEATURE_INVENTORY §9 Data · 数据库迁移 / 维护（旧缓存包、旧证书、配对文件迁移） | Data → Core | Cancelled |
| Core MigrationRunner + DatabaseStack（归属 Core/App，在此注明） | FEATURE_INVENTORY §9 Data · 应用数据备份 / 恢复（SideBackup 独立应用 + 引擎） | Data → Core | Cancelled |
| Core DatabaseStack（归属 Core/App，在此注明） | FEATURE_INVENTORY §9 Data · 导入 / 导出工具（文件导入导出、加密备份） | Data → Core | Cancelled |
| Core DatabaseStack + SettingsStore.clearCache | FEATURE_INVENTORY §9 Data · 缓存管理（CacheManager） | Data → Core | Cancelled |
| Core DatabaseStack（归属 Core/App，在此注明） | FEATURE_INVENTORY §9 Data · Widget 数据同步（Core Data → Widget） | Data → Core | Cancelled |
| Core DatabaseStack + Signing CertificateStore（归属 Core/App，在此注明） | FEATURE_INVENTORY §9 Data · App Group / Keychain 共享容器（LiveStore 独立 group，与 LC/SS 不共享） | Data → Core | Cancelled |
| App（AppState 启动序列）+ NetworkProvider（归属 App，在此注明） | FEATURE_INVENTORY §9 Data · 启动引导 / 配对提示 / Minimuxer 启动序列 | Data → App | Cancelled |
| App（AppState 单页壳）+ DashboardStore | FEATURE_INVENTORY §10 Shell · 单页壳（无底栏：首页 + 顶部设置，健康 pill 居中置顶） | Shell → App | Pending |
| App（旧 TabBar 壳，保留作对照，不迁移） | FEATURE_INVENTORY §10 Shell · 旧 TabBar 壳（My Apps / News / Sources / Settings，保留作对照） | Shell → App | Pending |
| App（启动页 / Onboarding） | FEATURE_INVENTORY §10 Shell · 启动页 / Onboarding / 首次启动引导 | Shell → App | Pending |
| App（AppState / 场景委托） | FEATURE_INVENTORY §10 Shell · 应用启动 / 场景委托（openURL、通知、后台） | Shell → App | Pending |
| App + AutomationService.handleDeepLink | FEATURE_INVENTORY §10 Shell · LC 应用委托（启动、通知点按、健康 pill） | Shell → App | Pending |
| AutomationService.handleDeepLink + URLSchemeHandler | FEATURE_INVENTORY §10 Shell · URL scheme 处理（install / source / pairing / certificate / appbackupresponse） | Shell → App | Pending |
| AutomationService.handleDeepLink + InstallationService | FEATURE_INVENTORY §10 Shell · 文件导入（IPA / 配对文件，系统分享与文件 App 入口） | Shell → App | Pending |
| App + InstallationService | FEATURE_INVENTORY §10 Shell · 安装应用确认对话 / 导出证书对话 | Shell → App | Pending |
| App + InstallationService | FEATURE_INVENTORY §10 Shell · 导入按钮（文档选择 / TV 网页传输 / 触发旁加载导入） | Shell → App | Pending |
| App + SigningCenterStore | FEATURE_INVENTORY §10 Shell · 登录流程处理（SignInFlowHandler / PipelineHandler / PresenterProvider） | Shell → App | Pending |
| App（Widget）+ AutomationService | FEATURE_INVENTORY §10 Shell · AltWidget（活动应用小组件 / 应用详情小组件 / 锁屏文字+图标小组件） | Shell → App | Pending |
| App（Share Extension）+ InstallationService | FEATURE_INVENTORY §10 Shell · Share Extension（系统分享菜单内打开 guest / 安装 IPA） | Shell → App | Pending |
| App（Launch App Extension）+ RuntimeService | FEATURE_INVENTORY §10 Shell · Launch App Extension（从扩展启动应用） | Shell → App | Pending |
| App（LiveWidgetExtension）+ AutomationService | FEATURE_INVENTORY §10 Shell · LiveWidgetExtension（3 intents + legacy ViewAppIntent） | Shell → App | Pending |
| App（注：D-7 tvOS 不迁移） | FEATURE_INVENTORY §10 Shell · tvOS 支持（tvOS storyboard、Top Shelf、配对网页上传） | Shell → App | Pending |
| App + IPAService | FEATURE_INVENTORY §10 Shell · 应用内组件：AppInfo 视图 / Bundle 资源浏览 / Mach-O 查看 / 代码资源查看 | Shell → App | Pending |

**合计：190 行**（Signing 26 / Refresh 23 / Network 16 / Container 19 / Runtime 30 / SourceManager 9 / Settings 28 / Automation 15 / Data 8 / Shell 16 = 190，与 FEATURE_INVENTORY 总数一致）。

## 接口清单

### Services/（6 个文件）

| 文件 | 协议 / 类型 |
|---|---|
| Services/SigningService.swift | SigningEngine（signIPA / validateCertificate / importCertificate / refreshApplication）、SigningOptions、CertificateStatus |
| Services/InstallationService.swift | InstallationService（install 整条管线 + receive / parse / check / sign / installSignedIPA / verify / record 各阶段）、InstallationTarget（guest / sideloaded）、InstallationStage、InstallationRequest、InstallationRecord |
| Services/RefreshService.swift | RefreshService（refresh / refreshAll / refreshStatus / cancelRefresh）、RefreshResult、RefreshAllResult、RefreshMethod |
| Services/DeviceService.swift | DeviceService（pairingStatus / deviceInfo / checkDeviceReady / fetchUDID）、DeviceInfo、PairingStatus |
| Services/CertificateService.swift | CertificateService（证书 CRUD / 有效期查询 / 吊销）、CertificateRecord |
| Services/IPAService.swift | IPAService（parseIPA / parseAppBundle / createIPA / exportSignedIPA）、IPAMetadata |

### Network/（4 个文件，通用回环）

| 文件 | 协议 / 类型 |
|---|---|
| Network/NetworkProvider.swift | NetworkProvider（identifier / connect / disconnect / healthCheck / execute）、DeviceRequest、DeviceResponse、NetworkStatus、NetworkError |
| Network/LoopbackProvider.swift | LoopbackProvider（继承 NetworkProvider + loopbackEndpoint / overridePeerIP / excludedPeerIPs / isLoopbackReady / updateEndpoint）、LoopbackEndpoint（默认 10.7.0.1，可配置）、LoopbackProviderDescriptor |
| Network/LoopbackProviderManager.swift | LoopbackProviderManager（registerProvider / switchProvider / hasRunningTasks，切换保留任务状态、不在任务执行中切断连接） |
| Network/HealthCheck.swift | HealthCheckService（runHealthCheck / checkItem / evaluateOverallHealth）、HealthCheckItem（net / vpn / ipsec / ping / pairing + ddi / jit 展示项）、HealthCheckItemResult、HealthVerdict（green / red / orange / grey）、HealthCheckResult |

### Runtime/（4 个文件）

| 文件 | 协议 / 类型 |
|---|---|
| Runtime/RuntimeService.swift | RuntimeService（launchGuest / terminateGuest / guestState / listGuests）、GuestApp、ContainerState |
| Runtime/ContainerService.swift | ContainerService（容器 CRUD / 数据隔离 / 迁移钩子）、ContainerInfo、ContainerMigrationHook |
| Runtime/JITService.swift | JITService（enableJIT / jitStatus / disableJIT）、JITTool（占位枚举，无具体工具实现）、JITStatus |
| Runtime/MultitaskService.swift | MultitaskService（windowMode / setWindowMode / isMultitasking / openAppOnStage / closeAppOnStage）、MultitaskWindowMode（virtual / native——LCMultitaskMode 窗口模式，与网络无关） |
| Runtime/RuntimeServiceImpl.swift | RuntimeServiceImpl（启动编排：证书门 → 写 selected → JIT → 多任务/经典；dlopen 在 Wave L）、GuestLaunchEntry（selected 交接键） |
| Runtime/ContainerServiceImpl.swift | ContainerServiceImpl（容器 CRUD / 占用统计 / S4 遍历防护）、GuestAppRecord（Info.plist + LCAppInfo.plist + LCContainerInfo.plist） |
| Runtime/MultitaskServiceImpl.swift | MultitaskServiceImpl（窗口模式持久化 / 三级启动决策）、MultitaskManager（舞台注册表 + 通知）、FanQuickSwitchMachine（三阶段风扇状态机） |
| Runtime/JITServiceImpl.swift | JITServiceImpl（JITEnabler 0–6、csops 状态检查 JITCheck.c、SideJITServer / StikJIT / StosDebug / JITStreamer-EB 启用流） |
| Runtime/DownloadHelper.swift | DownloadHelper（后台会话 / 断点续传 / 源内安装状态）、LCSourceInstallPhase、InstallCompletion |
| Runtime/LCDownloadStore.swift | LCDownloadStore（下载记录 JSON 库 / 同版本替换 / 续传 sidecar） |
| Runtime/DownloadCircleState.swift | DownloadCircleState（44pt 圆圈几何 / 边缘吸附 / 位置持久化） |
| Runtime/CZFHostKeepAlive.swift | CZFHostKeepAlive（静默音频 + 后台任务 + 自适应看门狗 + Guest 配置/state JSON） |
| Runtime/TweakLoader/ | TweakLoader dylib 目标（5 个 vendored .m + CydiaSubstrate.framework 嵌入） |
| Features/RuntimeManager/RuntimeManagerStoreImpl.swift | RuntimeManagerStoreImpl（快照刷新 + 动作委托 + selected 启动入口分支） |

### Signing/（2 个文件）

| 文件 | 协议 / 类型 |
|---|---|
| Signing/SideSignAdapter.swift | SideSignServiceProvider（SigningEngine 背后的 SPI，Phase 2 实现，不引第三方包） |
| Signing/CertificateStore.swift | CertificateStore（Keychain-only 写入；明确禁止 UserDefaults 证书入口，审计 S2 硬性规则） |

### Automation/（2 个文件）

| 文件 | 协议 / 类型 |
|---|---|
| Automation/AutomationService.swift | AutomationService（handleDeepLink / performShortcutAction / registerSchemeHandler）、URLSchemeHandler、ShortcutAction（refreshAll / refreshSelected / refreshMain / installIPA / downloadIPA / getRefreshStatus / getNetworkStatus / getCertificateStatus / cancelTask） |
| Automation/BackgroundTaskService.swift | BackgroundTaskService（persistTaskState / restoreTasks / markTaskCompleted / beginExtendedBackgroundTask / endExtendedBackgroundTask）、BackgroundTaskState（状态持久化 / 恢复 / 幂等） |

### Features/（11 个 Store 协议文件，各含状态快照 struct + 动作方法签名，无 SwiftUI View，无默认实现）

| 文件 | Store 协议 |
|---|---|
| Features/Dashboard/DashboardStore.swift | DashboardStore（DashboardSnapshot） |
| Features/AppLibrary/AppLibraryStore.swift | AppLibraryStore（AppLibrarySnapshot、InstalledAppRow） |
| Features/SigningCenter/SigningCenterStore.swift | SigningCenterStore（SigningCenterSnapshot） |
| Features/CertificateCenter/CertificateCenterStore.swift | CertificateCenterStore（CertificateCenterSnapshot） |
| Features/RefreshCenter/RefreshCenterStore.swift | RefreshCenterStore（RefreshCenterSnapshot） |
| Features/ContainerManager/ContainerManagerStore.swift | ContainerManagerStore（ContainerManagerSnapshot） |
| Features/RuntimeManager/RuntimeManagerStore.swift | RuntimeManagerStore（RuntimeManagerSnapshot） |
| Features/NetworkCenter/NetworkCenterStore.swift | NetworkCenterStore（NetworkCenterSnapshot） |
| Features/SourceManager/SourceManagerStore.swift | SourceManagerStore（SourceManagerSnapshot、SourceRow） |
| Features/Automation/AutomationStore.swift | AutomationStore（AutomationSnapshot） |
| Features/Settings/SettingsStore.swift | SettingsStore（SettingsSnapshot） |

## 自查结果（2026-12-07）

自查脚本：python（大括号/圆括号平衡、协议方法文档注释、全文 grep、重复类型定义、Core 类型重定义检查）。

- **文件数**：29 个 Swift 文件（Services 6 / Network 4 / Runtime 4 / Signing 2 / Automation 2 / Features 11）。
- **大括号 / 圆括号平衡**：29 个文件全部平衡，无失衡。
- **协议方法文档注释**：全部 152 个 `func` 声明均有文档注释（`///` 或块注释），无遗漏。
- **“Loon”专属逻辑**：全文仅 1 处提及，在 `Network/LoopbackProvider.swift:59` 的注释中——“Loon 为当前实现，Phase 4 接入”，为任务允许的注释提及；无任何 Loon 专属逻辑进入接口或实现约定。
- **“Native”网络 Provider**：无。全文 “Native” 出现 3 处，均为允许项：`Network/NetworkProvider.swift` 注释“不建 Native Provider”（禁令本身）；`Runtime/MultitaskService.swift` 注释说明 virtual / native 是 LCMultitaskMode 窗口模式、与网络无关，以及枚举 case `native`（窗口模式，与已取消的网络 Native 无关，已在注释中写明区分）。
- **重复类型定义**：无。`RefreshResult` 只在 `Services/RefreshService.swift` 定义一次，`SigningService.refreshApplication` 只引用不重定义；`CertificateStatus` 只在 `Services/SigningService.swift` 定义一次，`CertificateService` 只引用。
- **Core 类型重定义**：无。`AppError`、`UnifiedTask`、`TaskState`、`TaskStage`、`TaskManager`、`UnifiedLogger`、`Configuration`、`EventBus`、`DatabaseStack`、`MigrationRunner` 均只在文档注释 / 签名中引用，未重定义（Core 由另一 agent 负责编写，尚未落盘，故本次未做编译验证）。
- **completion 回调**：无。全部协议方法均为 async / async throws。
- **模拟数据 / 静默成功**：无。无模拟数据；占位以全文件顶部“状态：Pending”标记，未使用 `fatalError("Not implemented — Phase N")`（协议无方法体，无需占位实现；Phase 2 实现方不得静默成功）。
- **UI / App 类型引用**：无。Features 文件中 “View” 出现处均为“不含 SwiftUI View”的排除性注释与 FEATURE_INVENTORY 原功能名引用；无 `import SwiftUI`，无对 UI/ 或 App/ 类型的引用。
- **Features 之间互相引用**：无。Store 协议只引用 Services / Network / Runtime / Signing / Automation 层的共享类型与 Core 约定类型名。
- **未做**：未 commit、未设 remote、未 push；未修改 `~/workspace/LiveStore-rename`；未碰 App/、Core/、UI/、Tests/、Resources/ 目录。

## 阻塞问题

1. **Core 尚未落盘，无法编译验证**：App/ 与 Core/（AppState、EventBus、TaskManager、AppError、UnifiedLogger、Configuration、DatabaseStack、MigrationRunner）由另一 agent 并行编写，截至本接口层完成时仍为空目录。本层只引用了约定类型名、未重定义；待 Core 落盘后需做一次全仓编译检查，核对 `RefreshResult` / `UnifiedTask` 等跨层类型的签名是否一致。
2. **账号 / 团队 / 门户类服务协议待 Phase 2 补齐**：FEATURE_INVENTORY §1 中 Apple ID 登录、会话、团队、App ID、设备、Profile、App Group、Anisette 共 15 行暂由 `SigningCenterStore` 承载展示侧入口，尚未有对应的服务层协议（如 AccountService / DeveloperPortalService 候选）；Phase 2 接线时需补定义，不得把门户调用写进 Store。
3. **§1 证书验证容差（存疑 D-1）**：FEATURE_INVENTORY 标注该功能存在性未证实；本层将其挂在 `SigningEngine.validateCertificate` 下，Phase 2 实现前需 srv 或原实现者指认具体位置，不得当作已确认功能实现。
4. **§3 tvOS 配对网页上传与 §6 新闻流（D-4 / D-7）**：两行已在表中注明“不迁移”，Phase 2 不得按本表为其新建实现。
5. **四步蜂窝续签 Begin / Continue / Finish 的 Intent 实体留 Phase 5**：本层只定义了 `AutomationService` 服务侧入口与 `ShortcutAction` 枚举；Step 缓存（`CellularWorkflowSteps.json`）的跨进程读写归属 Core DatabaseStack / App Group，待 Core 落盘后确认。
