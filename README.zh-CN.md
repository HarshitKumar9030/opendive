<div align="center">

<img src="Resources/OpenDiveIcon.png" width="128" alt="OpenDive 图标">

# OpenDive

**语音优先的 AI 助手：看得见你的 Mac 屏幕，并替你操作它。**

对它说话或输入任务。它会看屏幕、移动鼠标、点击和打字，就像一个人在用电脑；
屏幕上的伴随光标、状态胶囊和字幕会告诉你它正在做什么。

![Platform](https://img.shields.io/badge/macOS-14%2B-111827)
![Swift](https://img.shields.io/badge/Swift-6-F05138)
![Model](https://img.shields.io/badge/model-Gemini%20Live-4285F4)
![License](https://img.shields.io/badge/license-MIT-22C55E)
![Status](https://img.shields.io/badge/status-prototype-F59E0B)

[English](./README.md) · **简体中文**

</div>

---

OpenDive 是一个独立的开源项目，实现了 OpenAI Skydive 所代表的「让 AI 直接使用你的电脑」这一思路，
原生运行在 macOS 上，模型使用 Google Gemini Live。它目前是原型：在真实的 Mac 上可以端到端运行，
但也可能在你的真实桌面上犯错。它工作时请留意它的操作。

## 功能

- **语音对话。** 点麦克风直接说话。OpenDive 把麦克风音频实时传给 Gemini Live，在屏幕上用简短字幕回复你，
  需要时直接动手（「打开 Chrome 搜一下去东京的机票」「打开深色模式」「这个报错是什么意思？」）。一次会话可以连续提多个请求，随时可以打断它或改口。
  语音播报默认关闭（只会增加等待），可用 `voiceReplies` 开启。
- **文字任务。** ⌥⌘Space 打开输入框，输入任务；任务运行中再输入的内容会实时调整它（「换另一个窗口」）。
- **可见的伴随光标。** 一块带 OpenDive 箭头的玻璃小方块跟随智能体的指针，下面是状态胶囊
  （Connecting…、Working、Listening、Completed）和显示模型说话内容的黑色字幕。
- **你始终可以接管。** 移动鼠标或打字会推迟它的下一步操作；连按两次 Esc、⌘⇧.、胶囊里的 ■ 或 × 都能停止它。
  有风险的步骤可以先显示一个可取消的倒计时（`confirm`）。

## 环境要求

- macOS 14 及以上，Xcode 16 / Swift 6 工具链
- 能使用 Gemini Live 模型的 [Gemini API Key](https://aistudio.google.com/apikey)
  （默认 `gemini-4-live`，可用 `defaults write io.opendive.agent model <名称>` 更换）
- 在「系统设置 › 隐私与安全性」中授予：**辅助功能**（输入）、**屏幕录制**（截图）、
  **麦克风**（语音模式）

## 快速开始

```bash
git clone https://github.com/zicojiao/opendive.git
cd opendive
cp .env.example .env        # 然后填入你的 key
scripts/build.sh --run
```

如果你有 Apple Development 证书，`scripts/build.sh` 会用它签名。macOS 把辅助功能和屏幕录制授权绑定在签名上；
没有证书时使用临时签名，每次重新构建后都要重新授权。可以用 `OPENDIVE_SIGN_IDENTITY` 和
`OPENDIVE_BUNDLE_ID` 覆盖。

API Key 从环境变量 `GEMINI_API_KEY` / `GOOGLE_API_KEY` 读取，或从项目旁的 `.env` 读取，永远不会写进日志。

## 工作原理

```mermaid
flowchart LR
    Mic["麦克风"] -->|16 kHz PCM| Live
    Screen["ScreenCaptureKit 截图"] -->|JPEG + 上下文| Live["Gemini Live<br/>WebSocket"]
    Live -->|"computer(commands)"| Exec["执行器<br/>逐行执行"]
    Live -->|字幕| UI["伴随光标、胶囊、字幕"]
    Exec --> Input["CGEvent 输入"]
    Exec -->|结果 + 新截图| Live
```

模型只通过一个工具 `computer(commands)` 操作电脑，参数是几行简单的指令语言。指令按顺序执行；
任何一行失败都会跳过本批剩余指令，并松开所有按住的键和鼠标键。每批执行后，OpenDive 等屏幕不再变化，
重新截图，连同执行结果和上下文（时间、按住的输入、最近执行的指令、显示器）一起发回模型。

语音和文字任务共用同一套桌面控制。语音转写不会直接触发本机按键。需要按键时，模型根据用户指令和屏幕内容调用工具。

DiveKit 已移除 `DirectVoice` 和 `Agent.directionKeys` 两个快捷接口。应用可用 `Agent.startVoice()` 启动语音会话，通过 `Agent.onHeard` 接收转写。

### 指令语言

坐标是覆盖截图的 0–1000 网格。

```
open APP · url ADDRESS
move X,Y [fast|balanced|deliberate|PTS/S] · move +DX,-DY
click [left|right|middle] [N] · click X,Y [BUTTON] [N] · doubleclick X,Y · rightclick X,Y
drag X1,Y1 X2,Y2 · hold KEY|left|right|middle · release
scroll X,Y up|down|left|right [N] · scroll DY[,DX]
type TEXT · press cmd+l [N] · wait MS · display ID
confirm MS X,Y TEXT                      危险步骤前显示可取消的倒计时
rect|line|arrow X1,Y1 X2,Y2 [COLOR] [id NAME] · circle CX,CY,R · label X,Y [COLOR] : TEXT · clear [NAME]
say TEXT · done TEXT
```

标注（`rect`、`arrow`、`label` 等）只显示给你看，不会出现在模型的截图里。

## 隐私：哪些数据会离开你的 Mac

- **发送给 Gemini Live（Google）：** 任务开始时和每批指令执行后，指针所在显示器的截图；你的任务文字；
  语音模式下的麦克风音频。
- **只留在本机：** `~/Library/Logs/OpenDive/` 中的任务日志。
  默认只记录耗时、指令类型和错误，不保存截图和文字内容。`defaults write io.opendive.agent logLevel debug`
  会额外保存模型看到的每张截图和完整文字（便于调试）；设为 `off` 则什么都不写。

开始任务前，请把私密窗口移出屏幕。

## 配置

| 设置 | 默认值 | 说明 |
|---|---|---|
| `defaults write io.opendive.agent model NAME` | `gemini-4-live` | Live 模型 |
| `… settle -float S` | `1.0` | 操作后等待屏幕稳定的最长时间 |
| `… silenceMs -int MS` | `350` | 静音多久算你说完一句 |
| `… mediaResolution LOW\|MEDIUM\|HIGH` | `HIGH` | 发给模型的截图清晰度 |
| `… logLevel off\|metrics\|debug` | `metrics` | 任务日志保存哪些内容 |
| `… voiceReplies -bool YES` | 关 | 同时用语音播报回复（播报时麦克风静音） |
| `… voiceProcessing -bool YES` | 关 | 系统回声消除（部分 Mac 上会导致无声） |

脚本和测试可以使用 `opendive://` URL。由于任何网页或应用都能打开这些链接，默认情况下它们只能打开输入框
（`run` 只会把任务填进去，仍需你自己按回车）或停止任务。要启用下面这些入口，需要在你自己的 Mac 上明确开启：

```bash
defaults write io.opendive.agent allowURLControl -bool YES
open -g "opendive://run?task=Open%20Chrome%20and%20search%20for%20weather"   # 智能体任务
open -g "opendive://exec?lines=open%20Google%20Chrome"          # 直接执行指令，不调用模型
open -g "opendive://voice"                                       # 开始语音会话
open -g "opendive://stop"
```

## 目录结构

| 路径 | 内容 |
|---|---|
| `Sources/DiveKit/Commands` | 指令语言与解析器 |
| `Sources/DiveKit/Input` | CGEvent 输入驱动、键位表、应用启动 |
| `Sources/DiveKit/Screen` | ScreenCaptureKit 截图、网格映射、画面变化检测 |
| `Sources/DiveKit/Model` | Gemini Live 客户端、密钥读取 |
| `Sources/DiveKit/Audio` | 双向语音 |
| `Sources/DiveKit/Agent` | 智能体循环、执行器、任务日志 |
| `Sources/OpenDive` | 应用本身：输入框、伴随光标、字幕、标注、菜单、URL scheme |

## 使用 Gemini Live 的经验

- Live 模型只能用音频回答：通过函数调用来操作，从输出转写里读取它说的话。
- 以 `realtimeInput.video` 发送的截图模型基本看不到；要用 `clientContent` 内联图片发送。
- 在 `toolResponse` 之前发送的图片会被忽略。先用 `scheduling: SILENT` 回复调用，再把新截图和结果作为新一轮发送。
- 操作没有改变画面时要明确告诉模型（比较上一步操作附近的画面），否则它会重复无效操作，还会报告并未发生的进展。
- 模型在调用工具前说话会让操作延迟好几秒。要求它步骤之间不说话后，每步的中位耗时从 2–6 秒降到约 1.8 秒。

## 已知限制

- 每步一张截图（不是连续视频），变化很快的画面可能漏看。
- 按键和点击作用于当前最前面的应用。
- 智能体工作时隐藏系统光标用到了一个 CoreGraphics 私有接口。

## 参与贡献

欢迎提 Issue 和 Pull Request。提交前请运行 `swift test`，并且不要提交 API Key 或 `.env` 文件。

## 致谢

键位表改编自 [open-computer-use](https://github.com/iFurySt/open-computer-use)（MIT）。
思路参考了 OpenAI 的 Skydive、[trycua/cua](https://github.com/trycua/cua)、
[simular-ai/Agent-S](https://github.com/simular-ai/Agent-S) 和
[google-gemini/computer-use-preview](https://github.com/google-gemini/computer-use-preview)。
详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

OpenDive 与 OpenAI、Google 没有任何关联，也未获得其认可。

## 许可证

[MIT](LICENSE)
