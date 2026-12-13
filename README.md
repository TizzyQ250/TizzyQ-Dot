# TizzyQ Dot 3.6.0 (10)

[下载 3.6 安装工程](https://github.com/TizzyQ250/TizzyQ-Dot/releases/tag/v3.6.0) · [安装与双表架构](Architecture.md) · [云端连接说明](Cloud/README.md)

解压 `TizzyQ-Dot-3.6.zip`，进入同名目录 `TizzyQ-Dot-3.6`，先打开「先读我.html」。压缩包包含 iPhone、Apple Watch 和 Mac 的 Xcode 工程，安装时由本机 Xcode 签名。交给 WorkBuddy 部署时，复制 `WorkBuddy.txt` 全文。只想看界面时打开 `Preview.html`，它使用本地示例回复，不会发起真实通话或访问你的账户。

**想用 Claude、DeepSeek 或 Kimi 语音对话？** 在手机「xem API」里保存一个可用的文字模型，打开「语音助手」。只需要该站的专用令牌，无需 OpenAI 密钥。可选模型以你的账号目录为准。

## 从 3.5 覆盖升级

先正常退出旧 Mac 版。保留原工程和签名配置，解锁并只连接目标 iPhone。运行 `bash WorkBuddy.command --diagnose` 检查 Xcode、SDK、设备与本机进程。双击 **Update.command**，顺序执行 `--upgrade` 和 `--mac`。请沿用原开发团队。如有原来的 `Personal.xcconfig`，将它放入新工程。如果没有，安装助手会尝试从手机上唯一匹配的旧应用识别原标识。找不到、标识不一致、存在多个目标或发现较新版时，覆盖流程会停止。不要先卸载或为升级随机更换前缀。系统是否允许原位更新由实际签名决定。

脚本会核对签名、健康能力和装后版本。Mac 使用新工程目录的构建产物，旧工程目录保留。iPhone 内嵌手表包更新后，依次切换到每块表，在 Watch App 等待同步，按下文逐块复核。双向自检应显示 3.6.0 (10)，两端更新后才能使用新版手表语音助手。首次安装仍可用 Install.command。

## 3.6 常用入口

- **ChatGPT 网页**。iPhone 左上角点「对话历史 → ChatGPT 网页」，也可从「云端与账号」打开。Mac 打开「对话历史 → ChatGPT 网页」。在官方页面登录，从网页侧栏继续已有对话。手表「工具 → 手机接续 GPT」只在配对 iPhone 的应用首页显示提示，点按后才会进入网页面板。
- **下次继续**。保持使用同一浏览器和账号。登录过期需要本人重新认证。可保存一条普通对话、GPT 或项目网址作为默认入口，iPhone 与「项目」面板共用这个书签。请使用地址栏的链接，不要创建公开分享链接。应用内浏览器和 Safari 可能不共用会话，登录验证不顺时选「系统打开」或复制网址到 Safari 普通标签页。官方聊天、记忆与 API 对话分别管理。
- **本机对话**。iPhone 和 Mac 左侧可分别搜索、切换、新建、改名或删除普通对话。默认本机保存，最多 100 段、每段最近 32 轮，文件上限 4 MiB。可关闭保存，原有记录由本人删除。草稿、临时对话、联网和带项目摘录的问答不进入普通历史。设备间不自动复制，未保存的 3.4 内容无法追溯。Mac 普通对话需单独填写 OpenAI API 密钥，关窗或休眠即清除。
- **手机和手表**。两端都打开应用。点手机首页的手表状态，再点「双向连接自检」。成功时显示手表版本和往返毫秒数。也可点表上首页的 iPhone 状态。若显示可达但没有回执，请检查当前活动手表、两端版本及前台状态。
- **语音诊断**。在「模型和声音 → 语音自检」先看系统权限和输出设备，点「本机试音」验证扬声器。点「本机测麦克风」并单独确认后可检查音频输入。退出其他通话或断开蓝牙耳机再试。「核对语音模型」查询项目目录，「测试通话连接」使用保存的设置建立一次 OpenAI 连接，收到会话确认即关闭，最长 20 秒。不发送音频、聊天和项目内容，不请求生成。握手通过仍需本人实测一通电话。
- **健康报告**。手机解锁后，在「健康 → 健康读取检查」选择项目并检查。这个检查不采集样本。建议先只选步数，实际读取时按系统提示授权。已授权但报告为空时查看 Apple 健康中对应日期的数据和读取范围。系统可能无法区分拒绝和没有记录。能取到的项目独立生成报告。手动模式或签名异常时请检查 HealthKit 并用同一团队重签。
- **Mac 配对**。选择「仅测连接」，无需辅助功能权限。iPhone 选择「连接 Mac」，手表选择「遥控」，分别搜索附近的 Mac 并核对六位数字。可同时连接两个来源。验证成功后需要遥控再选择「开始接收」并按需授权。快速重连仍然需要本人确认新的配对码。

## 其他主要功能

- **两块手表**。Series 6 和 Ultra 3 共用一个安装包。先在 Watch App 选中当前佩戴的表，打开 Install.command，选 5 查看状态，再按需选 6 或 7 修复，选 8 或 9 查版本。请阅读 [架构与安装](Architecture.md)。手机首页点手表状态可重新检查。原始动画图集保持不变，三端应用图标使用高清重绘版本。
- **多模型对话**。默认入口继续用官方 OpenAI。iPhone 首页也可单独打开「xem API」，无须填写 OpenAI 密钥。手表在「工具 → xem API」使用手机已经选定的模型。
- **运动趋势与训练记录**。iPhone 的「健康」里可按需查看 7 天或 30 天的本地趋势，单独授权补记一条本人已完成的训练。可先预览摘要再选择是否让 GPT 分析。
- **账号与云任务**。手机点「云端与账号」，官方 App 或浏览器管理 ChatGPT 会话。可选个人中转把表上确认的任务交给一个指定的 Codex Cloud 环境。详见 [部署与撤销](Cloud/README.md)。

## 使用 xem API

1. 在 iPhone 首页打开「xem API」。点「检查此 iPhone 的连接 · 无需密钥」。探测只向 [第三方站点](https://ai.xem8k5.top/) 的模型接口发出无凭据请求，不生成内容。该站返回预期的身份验证提示时，说明当前网络能到达接口。403、网络超时或页面格式不符时，需在自己的 Wi-Fi 或蜂窝网络复查。
2. 在该站创建独立、有限额的访问令牌。粘贴到手机的「设置专用密钥」中，点「验证并读取对话模型」。所列候选来自该令牌的 /v1/models，并按 GPT、Claude、DeepSeek、Kimi、Gemini 及其他分组。可搜索名称或分组。服务商自定义名称不代表官方发布或已验证模型身份。
3. 选中模型，点「保存并开始对话」。密钥保存在 iPhone 的本机钥匙串。首次联网生成可能计费。官方 OpenAI API、ChatGPT 登录和该站的令牌分别管理。切换密钥或模型会清空该窗口的临时会话。若移除本机密钥，服务商处的令牌仍需本人管理。
4. 手表使用同一入口前，先在解锁的 iPhone 打开 TizzyQ Dot。请求只包含当前问题与此设备独立窗口最近最多六轮文字，第三方可能存储和处理这些内容。不要在问题中粘贴凭据、健康资料或其他敏感信息。
5. 普通对话选用兼容的 /v1/chat/completions。模型元数据只声明 Messages 或 Responses 时，分别使用 /v1/messages 或 /v1/responses。每次发送只调用一个生成接口。请求不跟随重定向，不使用 Cookie，不自动转发给其他服务。模型列表、配额和实际可用性取决于服务端。网络超时后请先核对站内用量。

### 用选中的文字模型连续交谈

- **手机发起**。在「xem API → 语音助手」核对模型，点「同意并开始」。按需允许语音识别和麦克风。普通话默认在手机本机识别，只有主动开启「本次允许 Apple 联网识别」后，声音才可能由 Apple 在线处理。
- **手表发起**。在 iPhone 点「xem API → 准备手表语音 → 检查并申请语音识别」。保持两端应用在前台，在当前手表点「工具 → xem API → 检查 iPhone」，核对模型后点「语音助手 → 同意并开始」。麦克风在手表上，配对 iPhone 负责离线识别普通话。若手机缺少离线语言资源，可先在手机端使用联网识别或改用文字。
- **连续追问**。停顿后自动发送识别完成的问题，不必逐轮点发送。系统朗读回答的前 260 字，读完继续听。点小龙或举手键打断，点「暂停」后可手动继续。每轮最多说 45 秒，单次最长 10 分钟。退到后台会挂断。切换模型前请先挂断。
- **信息与用量**。手机将当前问题和本次语音会话最近最多 6 轮文字发给 ai.xem8k5.top，音频不交给该站。语音与普通聊天、健康、项目及 OpenAI 通话分开。第三方可能留存文字并计费，打断前已发出的请求也可能收费。请勿说出密码、密钥等敏感信息。

## GitHub 版本与同步

[TizzyQ250/TizzyQ-Dot](https://github.com/TizzyQ250/TizzyQ-Dot) 是公开仓库，开发分支为 `main`。历史版本保留在 [发布标签](https://github.com/TizzyQ250/TizzyQ-Dot/tags) 中。安装 3.6 用发布页的工程包。需要 Git 历史与后续更新时，在 Mac 终端运行以下命令。

```sh
git clone https://github.com/TizzyQ250/TizzyQ-Dot.git
cd TizzyQ-Dot
git pull --ff-only
```

**仅供仓库所有者使用的自动同步。** 在装有 GitHub CLI 的 Mac 上用 TizzyQ250 登录。在完整 Git 副本中运行 `bash SyncGitHub.command --setup`，脚本会核验账号、仓库编号、地址与可见性，推送 `main` 和本地已有的 `v3.3.0` 至 `v3.6.0` 标签。首次推送经核对后才会开启该副本的提交后同步。已经下载 3.6 发布包的用户如需同步，请改用最新的 `main` 副本，保留自己的签名配置。

- 启用后，提交到该副本 `main` 的内容将自动尝试上传并公开。未提交的文件保留在本机。
- 用 `bash SyncGitHub.command --check` 核对本地和远端。断网后可用 `bash SyncGitHub.command --push` 重试。其他副本要单独更新。
- 远端出现新提交、同名标签指向不同版本或权限不足时，脚本会保留本地提交并停止，不强制覆盖远端。
- 暂停同步用 `bash SyncGitHub.command --disable`，恢复用 `bash SyncGitHub.command --enable`。设置仅对当前 Git 副本生效。
- 提交前用 `git diff --cached` 核对内容。不要提交 API 密钥、证书、个人签名配置、健康数据或聊天导出文件。文件名过滤无法发现正文内的所有敏感内容。

## OpenAI 实时通话与原生 Dot

- **免录音自检**。手表点「工具 → 通话自检」，手机端保持前台。这里显示配对请求的往返时间、手机前台状态、密钥配置和当前接话停顿。不会启用麦克风或发起付费 API 请求。密钥是否有效、额度和模型权限要等实际接通时才能确认。
- **按自己的语速接话**。在 iPhone 的「模型和声音」选择「快速」420 毫秒、「自然」650 毫秒或「耐心」1,000 毫秒。选择立即保存在本机，从两端下次通话起生效。说话中间常需思考，建议用「耐心」。该时间用于判断是否说完，语音合成和网络还有额外耗时。
- **从通话接到原生 Dot**。看到自己的字幕后，点「挂断并写给 Dot」立即停麦，核对最后一段可见字幕并修改。手表点「传到 iPhone」，手机点「存为待核对任务」。只暂存你核对的文字，不附上模型回答、声音、健康或项目资料。普通对话也可用最近一次提问起草，联网结果不提供此操作。交给 Dot 的任务仍需在 ChatGPT 或系统邮件里本人发送。

## 第一次使用

1. 先在 Mac 上安装 iPhone 应用，再到配对手机的 Watch App 检查手表端。两端都打开 TizzyQ Dot，手表首页应显示「iPhone 已连接」。
2. 在 iPhone 的「模型和声音」里填写个人 OpenAI API 密钥。请勿把密钥交给 WorkBuddy。密钥所属的 API 项目需有相应权限和可用额度。本工程的 OpenAI API 请求按项目额度和实际用量计费。官方 ChatGPT 的原生 Dot 另按账户方案提供。
3. 想先核对文字时，在手表点「打字问」或麦克风，在 iPhone 点「听写」。想连续说话时，在手表点「通话」或在 iPhone 点「实时通话」。这两种语音操作的数据流不同，请先读下方的通话说明。
4. 要听自己的原生 Dot，请打开 iPhone 上的 ChatGPT 官方 App，进入 Dot 对话，轻点电话图标。想从手表交代任务时，可在「工具 → 原生 Dot」起草，传给手机后再由本人审核发送。账户和工作区需已开通对应功能。

**请勿让自动化工具点击真实通话入口。** 已同意过的设备可能在点击后直接接通。应用不在启动时自动拨号。离线测试无需密钥、语音录制或个人资料。

## 本次设备核对

Series 6 用户提供的 23U5040d 对应 watchOS 26.6 beta 2。另有 Apple Watch Ultra 3（watchOS 27.2.1，24S132）和 iPhone（iOS 27.2.1）。设备检查使用本机 Xcode 报告的版本，不会把用户提供的值当作实测结果。Apple 的 Device Support 和 SDK 列含义不同。保留 iOS 17、watchOS 10 的最低要求。只读设备检查使用私有临时目录处理系统返回的信息，正常结束时清理。不打印设备名称、序列号或唯一标识。设备清单中没有手表时，需继续在 iPhone 的 Watch App 内确认。

应用名统一为 TizzyQ Dot。内部 Bundle ID 后缀和蓝牙密钥派生标记保留旧值，新目录沿用旧版 Personal.xcconfig 和相同开发团队时可保留原签名标识。关于新版本软件兼容性，请参阅 [Apple Xcode 支持表](https://developer.apple.com/support/xcode/)。

## 使用路径

- 手表保留原始 TizzyQ 图集和 20 组动作。普通聊天会参考双方文字切换神情。通话时，角色还会根据聆听、思考和说话状态以及音量调整点头和口型。动画根据声音强弱选帧，不做逐音素口型识别。
- 默认对话走配对的 iPhone，连接 OpenAI 的 GPT 对话模型（Responses 和旧式 Chat Completions）。对话不需要 Mac 开机。原生版与网页演示有独立实现。
- 已有回答可以按需朗读。实时通话独立使用 OpenAI Realtime，可静音、打断和挂断。OpenAI 声音由 AI 合成。
- 触控、表冠、翻页沿用手表与 Mac 的蓝牙直连。模型没有任何操作 Mac 的工具或权限。

## 结构与本机构建

| 名称 | 内容 |
| --- | --- |
| TizzyQDotPhone | iOS 17+ 配套应用，包含 Apple Watch 应用 |
| TizzyQDotWatch | watchOS 10+ 主界面、系统听写、手表与手机通信、语音、蓝牙遥控 |
| TizzyQDotMac | macOS 13+ 接收端，适配 Intel 与 Apple 芯片 |
| Shared/ChatGPTWebPanel.swift | 官方网页、系统浏览器和本机钥匙串书签 |
| Shared/ConversationHistory.swift、Phone/ConversationShelf.swift、Mac/MacConversations.swift | 两端独立的本地对话记录、私密模式与搜索 |
| Phone/VoiceCheck.swift、Phone/HealthAccess.swift | 音频路由、权限检查和健康数据可用性 |
| Phone/MacLink.swift、Watch/WatchLink.swift | iPhone 和手表共用的 Mac 蓝牙连接协议 |
| Support/Upgrade.sh、MacStatus.swift | 升级前后标识、签名、版本和启动状态检查 |
| Shared/Dialogue.swift | 消息协议、上下文上限、来源与媒体分片校验 |
| Phone/Intelligence.swift、ModelCatalog.swift | GPT 对话、模型发现、网页搜索、语音与钥匙串 |
| Phone/PhoneBridge.swift | WatchConnectivity 消息分发、短时结果缓存、后台执行与过期处理 |
| Phone/VoiceInput.swift | iPhone 普通话识别与麦克风生命周期 |
| Phone/ImageStudio.swift、ImageService.swift | 独立的 GPT 图片生成、取消、原图预览与分享 |
| Phone/WatchThumbnail.swift | 使用 ImageIO 下采样，再编码为 JPEG 预览 |
| Phone/RealtimeVoice.swift | 可选的 WebSocket 单段朗读、转录一致性检查与 WAV 合成 |
| Shared/LiveView.swift、LiveCall.swift、LiveAudio.swift | 两端通话确认、界面、麦克风、播放与退出处理 |
| Shared/LiveProtocol.swift、WristCodec.swift | 手表与手机之间的音频帧、顺序与 IMA ADPCM 编解码 |
| Phone/LiveRelay.swift、LiveSocket.swift | 前台单通话转发、Realtime WebSocket、字幕与打断 |
| Phone/ProjectPanel.swift、ProjectContext.swift | ChatGPT 书签、导出文件本地解析、摘录预览和确认 |
| Phone/DotMail.swift | Dot 邮箱格式和任务草稿校验 |
| Phone/HealthPanel.swift、WorkoutLog.swift | 健康首页、运动记录及授权后补记训练 |
| Phone/ActivityReportView.swift、Shared/ActivitySummary.swift | 分期统计、趋势图、文字导出和单次 GPT 解读 |
| Phone/XEMPanel.swift、XEMClient.swift、Watch/XEMView.swift | 第三方对话、模型筛选和独立凭据 |
| Shared/XEMVoiceCall.swift、XEMVoiceView.swift、XEMReader.swift | 多模型语音界面、轮流收听和系统朗读 |
| Shared/XEMVoiceProtocol.swift、Phone/XEMRecognition.swift、XEMVoiceRelay.swift | 语音分片、普通话识别、独立临时上下文与模型转发 |
| Phone/CloudPanel.swift、CodexRelay.swift、Watch/CloudView.swift | 账号入口及经过授权的云任务 |
| Shared/HealthReport.swift、Mac/HealthDesk.swift | 当日数字汇总、JSON 校验导入、本机查看和独立的模型请求 |
| Watch/PhoneLink.swift | 状态同步、只读重试、查询未完成的请求、分段音频和图片重组 |
| Shared/Companion.swift、MoodRules.swift | 原图 8 列 × 11 行、11 类语境提示与音量平滑，低电量模式或减弱动态效果时静止 |
| Support/FindPhone.swift、VerifyInstall.swift、WatchInstall.sh | 筛选手机和手表，核实开发描述文件和安装版本 |

在解压目录用 bash 执行下面的命令。每条都是独立入口。安装命令包含检查。

```sh
bash WorkBuddy.command --diagnose
bash WorkBuddy.command --devices
bash WorkBuddy.command --upgrade
bash WorkBuddy.command --check
bash WorkBuddy.command --install
bash WorkBuddy.command --repair-s6
bash WorkBuddy.command --verify-s6
bash WorkBuddy.command --repair-ultra3
bash WorkBuddy.command --verify-ultra3
bash WorkBuddy.command --mac
bash WorkBuddy.command --open
```

Apple 设备配对、开发者模式、证书及签名由本机 Xcode 负责。Intel 机器使用完整的 Xcode 26。Sequoia 15.6 起的 15.x 或 Tahoe 26.0–26.1 可选 Xcode 26.3，Tahoe 26.2 起的 26.x 可选 Xcode 26.6。请先确认 macOS 与机型支持范围。手动构建时将 TizzyQDotPhone、TizzyQDotWatch 两个目标设为同一开发团队。配置生成于 Personal.xcconfig，换目录升级时可沿用。脚本不会删除旧配置，也不需要管理员密码。请保管好含设备信息的 .local-build 目录。

脚本退出码 1 表示环境问题，2 表示检查或无签名构建失败，3 表示设备或团队不唯一或未就绪，4 表示签名构建失败，5 表示 iPhone 安装失败，6 表示 Mac 构建或启动失败，7 表示手表尚未核实，64 表示命令参数无效。--install 和 --upgrade 返回 0 表示手机端版本通过核验，仍需单独检查手表。--repair 和 --verify 对应的型号命令成功后，会显示手机内嵌应用与手表应用标识、版本核对结果。可用 bash Tests/InstallTests.sh 运行不接触真实设备的检查。

## 网络、用量与隐私

iPhone 端钥匙串使用 AfterFirstUnlockThisDeviceOnly。重启后至少解锁手机一次。iPhone 的个人 API 密钥只保存在手机上，不写入源码、WatchConnectivity 消息或 Mac 配置。请使用本人控制的个人项目及受限密钥。面向多人分发时应改为自己管理的鉴权后端。不要把含密钥的版本分发给他人。

### 对话与模型

OpenAI 默认 gpt-6-luna。内置 25 个对话模型候选项。GET /v1/models 只在用户点击时查询，滤除图片、音频等专用模型。返回模型并不保证具备 Responses 或 web_search 权限。支持用户填写自己的模型 ID。旧模型根据 ID 选择 Chat Completions，已下线的模型无法通过此工程恢复。Web 查询必须有已完成的工具调用和有效 HTTPS 引用。普通对话和联网查询关闭 API 的存储选项，服务商仍可能根据条款保留数据。手动输入和账户刷新都限制为 GPT 对话模型。应用不会在失败后自动改用其他模型。

手机和手表各自保留当前会话，普通问答与联网查传给模型的历史相互独立。上限可选 8、16、32 轮，默认 16。每轮历史最多保留 350 字问题、550 字答复，再按 15,000 个 UTF-16 单元限制总量，优先保留近期细节。超长字符或无文字的轮次可能跳过。经典模型额外控制字节量。手表聊天仅驻留在进程内。手机可关闭本机普通对话的保存。切换密钥、记忆长度或模型时更新配置标识，手表重新检查标识后隔离之前的上下文。

### 原生 Dot 通话与任务邮件

**听原生声音**。在最新版 iPhone ChatGPT 官方 App 中登录正确的账户和工作区，打开「Dot」标签或侧栏的「Dots」，进入自己的 Dot 对话，轻点电话图标。电脑端可打开 [ChatGPT Dots](https://chatgpt.com/dots) 查看和设置。移动浏览器暂不支持 Dots。可用性受账户、地区、版本及工作区设置影响，详见 [OpenAI 的 Dot 入门指南](https://help.openai.com/en/articles/20001530-getting-started-with-your-dot)。手表首页「通话」连接的是本工程的 OpenAI Realtime 会话，声音、记忆和任务权限都与官方 Dot 分开。

**把任务交给自己的 Dot**。需要该账户已开通 [Dot 电子邮件](https://help.openai.com/en/articles/20001732-set-up-and-use-your-dots-email)。即使有 Dot，邮箱功能也可能尚未开放。可以在官方 Dot 对话中请它设置邮箱，再从资料页复制地址。

1. 在 iPhone 打开 TizzyQ Dot 的首页「原生 Dot」。填入自己 Dot 的邮箱。可选在本机钥匙串记住地址。应用只检查地址格式，不能验证邮箱归属，请以官方 Dot 资料页为准。
2. 在手表首页进入「原生 Dot」，打字或听写一段任务，最多 600 字、4,500 个 UTF-8 字节。核对后点「传到 iPhone」。这一步只把你确认的任务文字传到配对手机，不附加通话音频、对话历史、项目摘录或健康数据。手机只在内存中接收一份待处理草稿，请先处理上一份。
3. 回到 iPhone首页「原生 Dot」，检查内容，在系统邮件编辑页再次核对。发件地址必须是拥有该 Dot 的 ChatGPT 账户邮箱。收件人只留自己的 Dot，不添加抄送或其他收件人。使用正确的发件邮箱需要先在 iPhone 配置邮件账户。本人点击发送后，邮件才会交给邮件服务处理。系统邮件 App 可能保留草稿和已发送副本。
4. 从邮件或官方 ChatGPT 查看后续消息。手表提示已转交只代表配对手机收到了草稿。应用不会自动发邮件、读取邮箱、同步回复或认定 Dot 已完成任务。没有邮箱资格时，可在 ChatGPT 官方 App 手动粘贴任务。

### ChatGPT 书签和项目摘录

在 iPhone 打开「项目」，按需使用以下入口。

- **ChatGPT 书签**。粘贴你有权限访问的 `https://chatgpt.com/g/…` 或 `https://chatgpt.com/c/…` 链接，可指向 GPT、项目或对话。请去掉网址的查询参数和片段。点「在本机记住入口」后，链接单独保存在本机钥匙串，可随时移除。「打开 ChatGPT 书签」只打开指定页面，不能用来呼叫个人 Dot。没有指定链接时打开 ChatGPT 首页。登录只在官方 App 或浏览器完成。登录不会给本工程提供网页会话、账号历史、项目权限、原生 Dot 工具或原有音色，也不会替代 API 密钥。
- **使用一段资料**。粘贴项目说明，或解压 [ChatGPT 官方数据导出](https://help.openai.com/en/articles/7260999-how-do-i-export-my-chatgpt-history-and-data)，在手机点「从导出文件选择对话」。每次选择一个 conversations.json 或 conversations-001.json 等分卷，文件上限 64 MiB，本地可见摘录合计上限 24 MiB。搜索标题，选择当前分支。默认「首尾兼顾」会同时保留开场和最近进展，「最近内容」偏向最后几轮。「手选轮次」允许选择 1 到 6 轮，按原顺序展示。省略处有「…」，组合超过 2,000 字会截取较长轮次的首尾。预览后点「放入编辑框」，核对并按需补充。只能解析可见的文本，不自动读取项目附件。文件过大或格式不同，可直接粘贴关键内容。
- **核对和启用**。摘录最多 2,000 字且不超过 16,384 个 UTF-8 字节。检查截断位置，删去凭据、私人资料和不可信指令。先设置 API 密钥，再点「确认使用项目资料」并同意。启用后，手机与手表后续的普通 GPT 对话和实时通话会把摘录发给 OpenAI，可能增加用量。联网查、画图和健康分析不附带这段资料。更改或清除资料会重置普通对话与草稿，并结束实时通话。点「清除项目资料和草稿」可停止使用。摘录只留在手机进程内，重设密钥或手机端进程结束后需重新选择。移除入口和清除资料是两个单独的操作。
- **带回 ChatGPT**。在 iPhone 的单轮问答下，或手机实时通话字幕仍显示时，点「复制本轮给原生 Dot」。文字进入本机剪贴板，设置为 2 分钟后过期。若正在通话，请在挂断前复制。挂断后到 ChatGPT 官方 App 中打开自己的 Dot 对话，自行粘贴，核对后发送。若目标是 GPT、项目或普通对话，也可在「项目」打开相应书签。复制本身不会打开网址或发送消息。请自行管理导出文件和已粘贴的副本。

项目摘录不会自动跟随 ChatGPT 的修改更新。继续使用原有聊天、项目文件、官方记忆或原生声音时，应在 ChatGPT 中操作。官方 [Sign in with ChatGPT 说明](https://developers.openai.com/siwc/quickstart/) 列出了身份与模型调用权限的范围。API 项目的模型列表与 ChatGPT 的项目内容互相独立。

### 实时通话

1. **接通前**。手机需要联网，API 项目需能使用所选实时模型。打开「我的实时字幕」还需要 `gpt-transcribe` 权限。从手表发起时，请将配对 iPhone 上的 TizzyQ Dot 保持在前台，抬腕打开手表应用。手机也能独立发起通话。两端共用一条会话，同一时间只支持一通。
2. **首次授权**。iPhone 和手表分别记住本机的同意状态。点「同意并接通」后，在发起通话的设备上允许麦克风访问。以后点通话可直接接通。要再次显示说明，在 iPhone 的「模型和声音」或手表「工具 → 语音设置」点「下次实时通话前重新确认」或「下次通话前重新确认」。这只重置应用内的确认。系统麦克风权限请在设备的隐私设置中管理。
3. **通话中**。未静音时，麦克风音频会持续发给 OpenAI，语音和转录可能分别收费。请等待「我在听」再说话，稍作停顿后等待 AI 回答。字幕用于辅助阅读，识别可能有误或缺失。可直接开口，或点小龙、举手键停止本轮回答。若设备不能启用回声消除，外放时会暂停上行声音并提示手动打断，换用通话耳机可再试。小龙口型跟随设备播放进度，字幕和音量驱动动作。静音会把后续上行语音换成静音采样，连接仍保持，结束请点红色挂断键。从手表发起时，也可在手机的转发提示栏挂断。
4. **结束和重连**。单次最多 10 分钟。切到后台、腕屏进入低亮度、通信超时或音频设备不可用时，通话可能结束。如果丢失一次配对回执，手表会查询开场结果，或用相同序号重试当前语音块一次。手机按序号去重，不会自动重拨。持续失联时会挂断，请让两端回到前台后自行重新接通。若配对链路跟不上录音，可改用手机直接通话或手表听写。扬声器回声影响对话时可尝试耳机。

通话通过 iPhone 建立 Realtime WebSocket，使用 24 kHz 单声道 PCM 音频和中文转录。只有手表与 iPhone 之间的 WatchConnectivity 链路使用独立 IMA ADPCM 分块压缩。密钥始终由 iPhone 读取。通话采用当前语音风格和语速，兼容时沿用已选音色或已授权的自定义声音。若选系统朗读或其他不适用于 Realtime 的预设，通话会使用 `marin`。在设置中选择系统朗读不会关闭实时通话的联网和计费。

同一通话中可连续追问。新通话不会恢复上次通话或普通聊天记录。应用不把通话录音和字幕写入历史，挂断清除当前语音上下文。「挂断并写给 Dot」只暂留最后一段用户字幕供本机编辑，若不需要可丢弃。已启用的项目摘录会在新通话中再次发送。主动复制的内容与服务商按条款保留的数据另行管理。通话不调用联网查、画图、健康数据库或 Mac 遥控。

### 图片生成

手机和手表均有独立「画图」入口。每次明确确认只向 OpenAI Images API 的 /v1/images/generations 提交一张图的请求。模型和画质按 ImageService.swift 中的可选列表校验。默认 gpt-image-2.6-flare、low、1024x1024，JPEG 压缩参数 85。手机还可选其他 3 个预设、medium 及横竖画幅。模型权限以账户为准。生成仅使用提示和设置，普通聊天提到画图不会自动发起请求。

校验单张 JPEG 的大小和尺寸，手机进程保留最新原图，分享后请自行管理副本。由手表发起时，iPhone 用 ImageIO 生成最长边不超过 480 像素、最多 240 KiB 的预览，分片发回手表。预览与语音分别检查类型、偏移和总长度。长请求应保持手机前台，离线后先查看手机端的原图和用量。取消无法保证已提交的请求不计费。

### 听写和单次朗读

手表选「打字问」或麦克风，使用 watchOS 提供的文本输入和听写选项。iPhone 点「听写」后按提示允许麦克风和语音识别。每段最多 50 秒，默认在设备上识别，允许联网识别后可能由 Apple 服务处理。文字可编辑和追加，核对后再发送。此听写流程只把确认提交的文字交给 OpenAI。需要直接传输声音时，请使用上面的「实时通话」。

实时模型可选 gpt-realtime-2.1-mini、gpt-realtime-2.1、gpt-realtime-1.5。Realtime 单次朗读支持 10 种预设，最多 110 字，约 2 MiB WAV，不打开麦克风。标准朗读可选 gpt-4o-mini-tts、tts-1、tts-1-hd，最多 260 字。后两者仅支持部分预设，不支持风格指令。标准朗读三款模型计划于 2027 年 1 月 6 日停用，具体以 [服务商公告](https://developers.openai.com/api/docs/deprecations/) 为准。停用后请选择系统朗读或可用的 Realtime。在线合成与试听可能收费。应用无法移植 ChatGPT 原生音色。

### 健康日记

Apple Watch 由系统同步至 iPhone 的健康数据库。手机按本人操作读取今日汇总、近期训练或指定周期的趋势，可能包含多个可用来源。Apple 健康的读取和写入权限分开申请。使用 HealthKit 的是 iPhone 目标。Health.entitlements 仅声明 HealthKit。若签名受限，可按安装指南用 Personal.xcconfig 同时清空 DOT_ENTITLEMENTS、DOT_HEALTH_FLAG，仅手动输入汇总。

手机端「运动趋势与报告」使用截至昨天的 7 或 30 个完整日，并对比前一期。可选步数、步行和跑步距离、锻炼时长、活动能量、静息心率与采样平均心率。缺失不当作零，记录不完整时限制比较。可预览文字报告，或逐次确认把汇总交给官方 OpenAI 分析，不传给 xem、Dot 或 Codex。

「运动记录」可查看有限数量的近期训练。补记需逐次核对运动类型、时间、时长并确认授权。仅创建手动体能训练，不补写步数、心率和卡路里。若手表已经记录同一训练，请勿重复补记。拒绝读取或缺失数据可能都显示为空。可在 iPhone 的「健康」中核对权限。

今日汇总可在手机直接使用当前模型分析，或由用户通过 AirDrop 传一份最多 512 字节的 JSON 汇总，再在 Mac 导入。本机查看无需密钥。Mac 上使用 OpenAI 需单独输入本次密钥，不会从 iPhone 导出。AI 只收到勾选的指标与固定提示，不带记录日期、普通聊天或原始采样，不联网搜索。每次都要确认。服务商可能留存数据。分享文件为明文，使用后请自行删除。外部文件严格校验格式与数值，不验证其真实来源。仅供日常回顾。

### 连接

普通提问、单次朗读和绘图通过配对链路按 UUID 标识操作，确认包丢失后改查结果，避免自动重新提交付费调用。手动点「重试」可能产生新的请求。手机进程内最多短暂缓存 6 项任务，普通请求约 2 分钟，画图约 4 分钟，供断线续取。后台时限由系统决定。语音以 40 KiB 分片传输，检查顺序、总长度与 2 MiB 上限。最近一次的语音保存在手表进程内存供重听。对话和音频不会由应用写入聊天数据库。表上不连接 iPhone 时，角色互动、呼吸与独立 Mac 遥控仍可用。

Mac 端每次重新配对均要求人工核对六位数字。手表和 iPhone 各自记住最近一次 Mac 的本地蓝牙设备标识，连接密钥临时生成。X25519 协商、承诺后公开、HKDF-SHA256 和序号校验保护固定操作消息。20 字节指令中有 11 字节消息认证标签。该层不额外加密动作内容。请只对自己的 Mac 批准连接。

## 验证

`--check` 会运行健康、模型、绘图、语音、对话和配对协议的离线测试，还会检查项目导入、Dot 邮箱校验、动作、音频编解码、通话协议与手机转发。随后无签名构建 iPhone 和内嵌手表应用，检查两个应用的配套标识及权限说明。也可单独执行以下 HTTP 模拟和角色动作测试。测试不会调用真实 API。

```sh
mkdir -p .local-build
xcrun --sdk macosx swiftc -swift-version 5 Shared/Dialogue.swift Phone/ModelCatalog.swift Phone/Intelligence.swift Tests/CloudTests.swift -o .local-build/test-cloud
.local-build/test-cloud
xcrun --sdk macosx swiftc -swift-version 5 Shared/MoodRules.swift Tests/MoodTests.swift -o .local-build/test-mood
.local-build/test-mood
```

真机验证请先核对两端构建产物的麦克风权限说明，以及手机的语音识别与健康读取说明。模拟测试无法验证 Apple SDK 编译与签名、真实设备配对、音频回声、后台调度、模型权限或实际语音效果。由本人决定是否进行会发送数据或可能计费的检查。

## 来源

- 用户指定的 TizzyQ ChatGPT 自定义宠物图集。三端使用同一张 1536 × 2288 PNG。素材仅随个人工程打包。
- 蓝牙传输与遥控交互参考 [WatchPad](https://github.com/SycamoresZhang/watchpad) 和 [Watch Mouse](https://github.com/svrohith9/watch-mouse)。本工程独立编写，无第三方运行时依赖。Linux 协议验证使用 [Swift Crypto](https://github.com/apple/swift-crypto)，Apple 平台直接使用 CryptoKit。
- [WatchConnectivity](https://developer.apple.com/documentation/watchconnectivity) · [Apple Speech](https://developer.apple.com/documentation/speech) · [OpenAI Responses](https://developers.openai.com/api/reference/resources/responses/methods/create/) · [网页搜索](https://developers.openai.com/api/docs/guides/tools-web-search/) · [语音合成](https://developers.openai.com/api/docs/guides/text-to-speech/) · [自定义声音](https://developers.openai.com/api/docs/guides/custom-voices/)
- [OpenAI 模型目录](https://developers.openai.com/api/docs/models/) · [停用公告](https://developers.openai.com/api/docs/deprecations/) · [Realtime](https://developers.openai.com/api/docs/guides/realtime-conversations/) · [OpenAI 图片生成](https://developers.openai.com/api/docs/guides/image-generation/) · [HealthKit](https://developer.apple.com/documentation/healthkit) · [Apple 能力表](https://developer.apple.com/support/app-capabilities/)
