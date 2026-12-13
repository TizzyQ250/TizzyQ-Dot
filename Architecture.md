# TizzyQ Dot 3.5 的设备与数据流

## 两块手表共用同一工程

| 设备 | 工作方式 |
| --- | --- |
| Apple Watch Series 6，40 或 44 毫米 | 按屏幕点数缩放角色，双列快捷入口，可滚动字幕，固定通话按钮，减少额外玻璃合成 |
| Apple Watch Ultra 3 | 宽屏快捷栏和更大的角色区，使用相同的配对与通话协议 |
| 配对 iPhone | 当前活动手表的网络代理、模型设置、健康报告与 Codex 配对保管 |
| Mac | Xcode 签名安装、蓝牙遥控接收、用户主动导入的健康汇总，可独立运行个人 Codex 中转 |

手表目标最低 watchOS 10，手机最低 iOS 17，Mac 接收端最低 macOS 13。编译保留 Xcode 标准架构。两块表各安装一次，同一部 iPhone 一次只向当前活动手表提供 WatchConnectivity 通道。系统的 isWatchAppInstalled 与 isReachable 分别代表已安装与当前可达。手机点自检后发送随机挑战，核对当前手表返回的随机值、版本和本次配对标识。手表端只有拿到有效应答才显示已连接。安装版本仍需在对应设备上确认。

切表时，PhoneBridge 为下一次连接生成新标识，结束原表语音，废弃未完成的旧表请求及迟到回复。手机本地草稿和聊天保留。每块表在应用仍运行时各自保留临时对话，切换模型会清空旧上下文。已送往第三方的请求可能仍执行或计费。

## 五条互相独立的路径

1. 手表聊天、通话及画图经 iPhone 访问 OpenAI API。API 密钥保存在配对手机系统钥匙串。通话由用户启动，切表后需重新接通。
2. 原生 Dot 使用同一账号的官方 ChatGPT App。手机通过系统打开官方服务，由官方保管登录与记忆。手表可以起草任务交给手机核对，未接管官方 Dot 的会话、声音或浏览器凭据。
3. Codex 使用手表上的明确指令，经 iPhone 访问本人配置的 HTTPS 服务。个人 Docker 容器使用独立的 Codex 登录，固定一个环境和分支。手机只保存中转配置和最近回执。详见 [部署说明](Cloud/README.md)。
4. 两块表的运动数据由系统同步到 iPhone 的 Apple 健康。iPhone 点选指标后按需申请读取权限。本机先计算当日数据或分期趋势。写入只用于本人确认补记的体能训练。可选 GPT 解读需预览汇总，单次直接发往 OpenAI。不会进入 Codex 中转、通话历史或项目资料。今日汇总可由本人另外导出到 Mac。

5. xem API 使用固定 HTTPS 地址。专用令牌仅由 iPhone 保存，手表只获得模型名和本次对话回复。两个设备保留各自专用的临时对话，和默认 GPT、健康分析、实时通话、图片生成及 Codex 身份互相隔离。

## 网页与历史记录

- iPhone 通过 SFSafariViewController 进入 chatgpt.com，支持切换到系统打开。Mac 使用 Safari 或默认浏览器。网页内的登录、账号、会话与记忆由浏览器和官方服务管理。应用不注入网页脚本，不接收 Cookie 或凭据。手表只能向本机发送接续提示，不接受自定义网址、消息正文或登录信息。
- 手动保存的对话链接在本机钥匙串中，只接受经过路径校验的 chatgpt.com 地址。应用不自动抓取当前网页或导入对话。退出账号需要在对应浏览器中完成。清除书签与删除网页历史是独立操作。
- 普通 API 对话使用应用支持目录下的本机归档。草稿和临时会话不落盘，修改模型后再次进入旧记录会提示。手表、联网搜索、项目、通话和健康报告不进入此归档。
- iPhone 和手表还可分别通过 CoreBluetooth 与 Mac 建立独立的配对连接。Mac 的「仅测连接」会返回测试回执，但不能注入遥控操作。手机和手表间的通话不经过 Mac。

## 安装与核验

旧版用户先运行 Update.command，覆盖更新 iPhone，并核对 Mac 启动。升级沿用原标识，原开发团队须有有效签名。助手检查签名和描述文件的健康授权，健康访问权限由用户在 iPhone 上决定。以下步骤用于分别检查两块表，安装已完成时直接复核。

1. 旧版用户保留原团队与 Personal.xcconfig。iPhone 用数据线连接 Mac，在 Watch App → 所有手表选中目标。佩戴并解锁，重启后确认开发者模式。另一块表可暂时摘下锁定。
2. 在工程根目录先执行 bash WorkBuddy.command --diagnose。检查型号、系统、开发者模式和连接状态。系统更新后不按旧构建号拦截。Apple 记录将 [23U5040d](https://developer.apple.com/news/releases/release-20260615f/) 列为 watchOS 26.6 beta 2。若安装异常，确认是否仍运行早期测试版以及可用系统更新。
3. 双击 Install.command。选 6 修复 Series 6，选 7 修复 Ultra 3。脚本尝试为指定表准备签名，重新安装配套 iPhone 包。只有手表型号、连接、签名与设备授权均能核对时才直装手表包。不会先卸载或清空应用。请勿并行运行两个安装流程。
4. 仍未验证时，在 iPhone 的 Watch App → 我的手表 → App（部分系统直接下滑）→ 可用 App 安装。也可在 Xcode 里选 TizzyQDotWatch 方案和目标实体手表运行。只有 iPhone 装好了时，手表可能仍在等待同步。iOS 普通应用没有静默强制安装权限。
5. 保留本机签名构建目录。选 8 或 9 复核对应表应用标识及版本。手机首页点手表状态 → 双向连接自检。表端点「工具 → 通话自检」。换表后重复。系统未报告完整版本时，脚本会保留未验证状态。

[Apple 的手表安装说明](https://support.apple.com/zh-cn/109023) · [开发者模式](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [Xcode 支持范围](https://developer.apple.com/support/xcode/) · [WatchConnectivity](https://developer.apple.com/documentation/watchconnectivity/wcsession)
