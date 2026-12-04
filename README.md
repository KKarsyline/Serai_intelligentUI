# serai intelligentUI

**作者**　Kitty（KKarsyline）、Codex 和 CC（Claude Code）

serai intelligentUI 让聊天里的 AI 可以用一张原生交互卡片来回答你。比如你和 TA 商量书桌该摆在哪儿，TA 可以在回复里放一张草图。你在图上圈出窗户和插座，点「一起看看」，TA 就在原对话里看到你标好的那张图。换成阅读周报，同一块位置也可以是一页图表，点「上周」就切换整页数据。

这个库适合已有自己的AI聊天页面、想给消息加上这类交互的人。Python 网关接收 AI 的流式输出，iOS 和 macOS 客户端用 SwiftUI 显示卡片。你可以继续用自己的 AI 服务、对话历史、消息气泡和附件服务。底层使用 **A2UI 的声明式界面协议、Express 编译器和 SwiftUI 渲染器**。[A2UI 项目](https://github.com/a2ui-project/a2ui)

![九张原生交互卡片总览，包括月相、法语词卡、睡眠周报、花体字转换器和手绘画布](assets/showcase/cards-overview.png)

## 一条回复里能做什么

| 能力 | 在聊天里的样子 |
| --- | --- |
| **由 AI 设计卡片外观** | AI 可以按内容安排图文的位置和比例，调整字号、文字层次和配色。 |
| **用数据驱动图表和表格** | 总量、图和明细表可以共用一组数据。支持条形、柱形、折线、面积、散点、饼图和环形图，可指定扇区颜色。表格支持可选表头和可变列数，宽表可以横滑。 |
| **做一个当场能用的小工具** | AI 可以随卡写计算规则和按钮动作。比如输入一段英文，设备即时生成花体，点一下就能复制。滑块、开关、取色器、可搜索的单选或多选列表、选项胶囊和单选菜单都能参与联动。 |
| **让插画动起来** | AI 可以画 SVG，把滑块绑定到图中某个部件的位置、大小或透明度，也可以写循环播放或停在末帧的动画。普通图片同样支持裁切、圆角和贴边展示。 |
| **画、听、导出** | 可以在空白画布或底图上画画、换色、逐笔撤销，把当前画面作为 PNG 发给 AI。词卡上的按钮可以读出指定文字；导出按钮可以只保存一幅图或一个具名区域。 |
| **将操作返回到对话中** | 点选、计算和预览可以留在卡里。想让 AI 接话时，按钮可以把所选内容发回原对话；AI 可以接着回复，也可以原位更新刚才那张卡。重开历史还能恢复保存的输入和笔迹。 |

### 苹果原生组件

![卡片里的时间滚轮、下拉菜单、系统键盘、底部弹窗、标签页与图表，以及系统取色盘](assets/showcase/native-controls.png)

### SVG 动画与交互

![同一只暹罗猫的两种动画：左侧自动播放，右侧随卡片操作改变心情和饱腹度](assets/showcase/svg-animation.gif)

## A2UI 提供了什么，serai intelligentUI 增加了什么

| 层次 | 使用的 A2UI 能力 | serai intelligentUI 在此基础上实现 |
| --- | --- | --- |
| 生成与渲染 | 网关用 Python Agent SDK / Core 解析 A2UI Express；客户端用 Swift 的消息处理器、`DataModel` 和 Surface 绘制原生组件。A2UI 本身支持渐进更新。 | 从 AI 的同一条回复里分出正文和多张卡，把卡片的连续修订放回正确的消息位置；普通发送、编辑、重新生成和断线续读共用这条路径。 |
| 组件与布局 | 从 A2UI v1.0 Basic 目录派生，沿用行列、文字、输入框、按钮、选择器及其数据绑定。 | 相对所用的 Basic 目录新增 `Table`、`Frame`、`Overlay`、`Chart`，并扩展列表布局、文字角色、图标名称、选择器呈现等 11 类已有组件的字段。serai intelligentUI 的 `Chart` 使用 Apple Swift Charts，选项列表与胶囊跟随卡片配色。 |
| 计算与动作 | A2UI 解析绑定路径和组件事件，也支持客户端注册函数。 | 每张卡可以携带自己的同步 JavaScript 程序。serai intelligentUI 把本地计算、画布、朗读、剪贴板和图片导出接到设备，把需要 AI 回应的动作送回聊天。 |
| 消息与历史 | Surface 有自己的标识、组件树和绑定数据。 | 将卡片归属到具体的聊天消息和分支，保存用户状态，处理重复写入与版本冲突，并按读取端能力展示同一份历史。 |

组件契约可以直接对照 [表格定义](chat-middleware/services/serai_table.json)、[v2 扩展目录](chat-middleware/services/serai_v2.json) 和 [Swift 端目录及渲染入口](MiaoChat/Sources/MiaoChat/InlineUICard.swift)。

## 接进自己的聊天应用

先用「一起读」走一遍卡片生成、输入保存和按钮回传，再把同一个接口接到你自己的 AI。下面的命令从仓库根目录开始。

### 本地跑通「一起读」

先启动 Python 网关。这个演示会逐段输出下文的卡片，使用本地 SQLite 保存输入，无需 AI 密钥。

```sh
cd chat-middleware
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python -m demo_host
```

打开第二个终端，从仓库根目录运行原生客户端：

```sh
cd MiaoChat
swift run IntelligentUIDemo
```

macOS 可直接使用上述命令。iOS 可在 Xcode 中打开 `MiaoChat-iOS/MiaoChatIOS.xcodeproj`，选择 iPhone 模拟器后运行；模拟器可以访问同一台 Mac 的网关。macOS 也附有 `MiaoChat-macOS/MiaoChatMac.xcodeproj`。

网关监听 `127.0.0.1:8765`，演示使用 `reading-demo` 对话。生成「一起读」后输入一句话，点「从这里读起」，下一条回复就会带上输入的原文。重新打开演示还能从历史中读回它。接真实 AI 时，在下一节替换 `stream_text` 和鉴权函数。[演示网关](chat-middleware/demo_host.py)

### 1. 让 AI 知道怎样写卡片

服务端使用 Python 的 `a2ui-agent-sdk==0.12.1`、`a2ui-core==0.7.1`。把 `services/inline_ui*.py`、`inline_visual_values.py` 与两份目录 JSON 保留在同一包中。每个支持卡片的回合使用 `TURN_INSTRUCTION` 提示 AI 可以生成卡片，并注册 `prepare_inline_ui`。AI 调用时，工具返回与客户端能力匹配的写法；其中包含组件、绑定、本地程序和宿主动作示例。显式要求制卡时可以在当轮直接提供写法。`GuideDelivery` 负责同一轮重复索取的处理。照片检索按需接 `find_card_photo`。[提示词、工具和完整编写说明](chat-middleware/services/inline_ui.py)

分享包有一个生成入口 `POST /api/v1/chat/completions`。新消息、编辑和重新生成都走这个入口，后两种请求分别带 `operation: "edit"` 或 `operation: "refresh"`，并用 `message_id` 定位原消息。按钮回传使用同一个入口的 `ui_action` 字段。[聊天 API 实现](chat-middleware/api/v1/chat.py)

**接自己的 AI。** 在 `chat-middleware/` 下用 Python 3.12 安装 `requirements.txt`。网关只调用一个函数 `stream_text(turn)`，它接收当轮对话并逐段产出可见文本。下面的 `my_chat` 代表你项目已有的 AI 调用和会话鉴权，请换成自己的导入：

```python
from api.v1.chat import create_app
from my_chat import authorize_conversation, stream_text

app = create_app(
    stream_text,
    database="chat.sqlite3",
    authorize=authorize_conversation,
)
```

`stream_text` 是异步生成器。把 `turn.messages` 和 `turn.instructions` 传给自己的 AI，把 `turn.tools` 登记为当轮工具。收到工具调用时，执行 `await turn.call_tool(name, arguments)`，把结果送回 AI；收到可见文本时，直接 `yield` 文本增量。画布提交的图片在 `turn.attachments` 中，由同一函数送入 AI 的图像输入。`authorize(request, conversation_id)` 检查当前用户对会话的访问权限，拒绝时抛出 HTTP 异常。把应用对象保存为 `app.py`，然后运行 `uvicorn app:app --workers 1`。参考实现使用单进程维护进行中的回复，SQLite 保存消息、卡片和可重放事件。[可运行的 HTTP 集成测试](chat-middleware/tests/test_chat_api.py)

**已有 FastAPI 主应用。** 挂载子应用时，让父应用显式管理卡片网关的生命周期，以便在接收请求前打开数据库。如果主应用已有 `lifespan`，把下面的 `async with` 合入现有的启动和关闭流程。

```python
from contextlib import asynccontextmanager
from fastapi import FastAPI
from app import app as cards_app

@asynccontextmanager
async def lifespan(parent):
    async with cards_app.router.lifespan_context(cards_app):
        yield

main = FastAPI(lifespan=lifespan)
main.mount("/cards", cards_app)
```

使用上面的挂载点时，客户端的 API 基址也加上 `/cards`，例如生成请求发到 `/cards/api/v1/chat/completions`。

下面是**AI 输出的正文**。实际发送时，`<a2ui>` 直接出现在回复中；Markdown 代码围栏用于向人展示源码。

```text
今天想一起读哪一段？
<a2ui>
surface("reading")
$/passage = ""
title = Text("一起读")
body = Column([title])
root = Card(body)
</a2ui>
<a2ui>
surface("reading")
field = TextField(label="贴一段原文", value=$/passage, variant="longText")
share = Button(Text("从这里读起"), action=Event("read_together", {passage: $/passage}, userMessage="从这里读起"))
body = Column([title, field, share])
</a2ui>
```

两个块使用同一个 `surface("reading")`。第一块挂载标题，第二块把输入框和按钮加进原卡。输入框写入 `$/passage`。点按钮时，会话里显示「从这里读起」，AI 同时收到 `passage` 对应的原文。需要纯本地计算的卡片，可以增加名为 `serai_logic` 的节点：`derive(state)` 的结果供 `$/derived` 绑定，具名 `actions` 由 `serai_run` 触发。两类动作的边界可参考 [卡片程序](MiaoChat/Sources/MiaoChat/InlineCardProgram.swift) 和 [本地运行时用例](MiaoChat/Tests/MiaoChatTests/InlineCardProgramRuntimeTests.swift)。

### 2. 把 AI 的文本增量接入已有的流

在服务端为**一次回复**创建一个 `InlineUIStream`，将 AI 的可见文本增量按到达顺序交给 `visible_events`。下面是生成入口内部的编译流程，使用上面的应用工厂时这一步已接好；`text_chunks` 是你的适配器从 AI 回复中读取的异步文本流。

```python
from services.inline_ui import InlineUIStream, SERAI_CATALOG_ID, visible_events

async def card_events(run_id, text_chunks):
    stream = InlineUIStream(run_id=run_id, catalog_id=SERAI_CATALOG_ID)
    segments, full_text = [[]], []
    async for chunk in text_chunks:
        async for event in visible_events(stream, chunk, segments, full_text):
            yield event
    async for event in visible_events(stream, "", segments, full_text, finish=True):
        yield event
```

把这些事件交给现有的 SSE 发送层，给每个事件加上本轮的 `run_id` 和单调递增的 `seq`。serai intelligentUI 的线路在 `data:` 里传 JSON，事件类型存在 JSON 的 `event` 字段中。宿主若把工具调用前后的回答分成多段，就在分段处向 `segments` 追加一个空列表。后续回合要更新来源卡时，按网关入口的写法传入 `source`、`storage` 和 `conversation_id`。[编译与事件生成](chat-middleware/services/inline_ui.py) · [消息、事件与恢复](chat-middleware/services/chat_history.py)

| 客户端收到什么 | 消息列表怎样处理 |
| --- | --- |
| `delta` | 将 `text` 追加到当前文本段；带 `inline_segment_index` 时按指定段归位。正文内会保留卡片的短摘要。 |
| `inline_ui` | `card` 是该修订的完整快照。按同一轮、同一张卡的 `id` 更新原视图；带 `source_message_id` 时更新对应历史消息。首份事件可携带 `inline_text_segments`。 |
| 最终消息或重连快照 | 用正文各段及 `inline_cards` 恢复消息。`segment_index` 选文本段，`offset` 是该段未经裁剪的 UTF-8 字节偏移；用渲染器在摘要所在位置嵌入卡片。断线后可用 `after_seq` 续读。 |

复用 serai intelligentUI 的 HTTP 契约时，发送请求的 JSON 使用 `inline_ui_version: 1`；支持画布、本地程序和宿主动作时，分别带上 `inline_canvas_version: 1`、`inline_logic_version: 1`、`inline_host_version: 1`。v2 客户端使用请求头 `X-Serai-Inline-Catalog: urn:serai:catalog:v2` 和 `X-Serai-Inline-Table: 2`。读历史和订阅流也沿用读取端自己的能力，让网关为该设备选择相应表示。[客户端请求与事件解码](MiaoChat/Examples/IntelligentUIDemo/IntelligentUIDemo.swift) · [兼容读取](chat-middleware/services/inline_ui_store.py)

### 3. 在消息里挂载卡片

Apple 客户端使用 Swift 6.2 或更高版本，部署目标为 iOS 26、macOS 26。在 Xcode 选择 **File → Add Package Dependencies… → Add Local…**，选中仓库里的 `MiaoChat/`，将 **IntelligentUI** 产品加入应用 target，然后 `import IntelligentUI`。在自己的 SwiftPM 工程中，也可以用 `.package(path: "../MiaoChat")` 引入，再将 `.product(name: "IntelligentUI", package: "MiaoChat")` 加进 target 的 dependencies。相对路径按你的目录调整。[Swift 包清单](MiaoChat/Package.swift) · [可运行的 SwiftUI 宿主](MiaoChat/Examples/IntelligentUIDemo/IntelligentUIDemo.swift)

**把卡片放回消息行。** 用 `JSONDecoder.KeyDecodingStrategy.convertFromSnakeCase` 把网关的 `card` 解码为 `InlineUICard`。同一会话持有一个 `InlineUISessions(save:)`，用 `InlineUIFragment.split(_:cards:)` 取出某段正文与卡片，再用 `IntelligentCardView` 挂载卡片。下面的参数来自你的消息行和聊天服务：

```swift
IntelligentCardView(
    card: card,
    conversationID: conversationID,
    owner: stableRowID,
    messageID: assistantMessageID,
    sessions: sessions,
    currentTip: { activeLeafID },
    send: sendCardAction
)
```

`owner` 是消息行的稳定标识，整次生成沿用同一个值。流式显示时 `messageID` 可以是 `nil`；收到 `done.assistant_message_id` 后把正式消息 ID 传回来，宿主便能写回输入、启用对话按钮。来源卡在历史中被更新时，用新快照更新对应消息。[原生卡片入口及回调签名](MiaoChat/Sources/MiaoChat/IntelligentCardView.swift) · [消息切分和状态会话](MiaoChat/Sources/MiaoChat/InlineUIMessageUI.swift)

| 宿主提供的回调 | 接到哪里 |
| --- | --- |
| `InlineUISessions(save:)` | 接收会话 ID、消息 ID、卡片 ID、状态、基础修订号和操作 UUID。调用下一节的 PATCH 并返回解码后的卡片。409 时解码服务端返回的当前卡片，抛出 `InlineUIStateError.conflict(currentCard)`。 |
| `send` | 收到会话 ID、可编码的 `InlineUIRequestAction` 与附件数组。启动原聊天的发送任务时返回 `true`；请求体包含 `ui_action` 和附件的 `serverID` 列表。回调接受动作之后，宿主仍需消费这次请求的回复流。 |
| `uploadImage`、`speak` | 按需提供。前者把本地 PNG 上传并返回附件 ID；后者接收文本与语言，返回可播放的音频数据。系统朗读在设备上完成。 |

### 4. 把一次点击送回原对话

网关在保存助手消息时，通过 `inline_ui_store.checkpoint` 把卡片写进同一笔数据库事务。接入其他数据库时，保留「来源消息 ID ＋ 卡片 ID」的关系，以及卡片结构的 `revision` 和用户状态的 `state_revision`。这样重新载入「一起读」时，输入框还能恢复上次的原文。[表结构、版本检查与写入](chat-middleware/services/inline_ui_store.py)

1. **编辑。** 用户在卡片里改值后，宿主把当前状态写到 `PATCH /api/v1/chat/messages/{mid}/inline-ui/{card_id}/state`，附 `conversation_id`、`base_state_rev`、`operation_id`（UUID）和 `state`。同一次写入重试沿用同一个 UUID；遇到 409 时读取响应中的当前卡再同步。
2. **提交。** 对话按钮取得点击时的快照，等这次编辑保存后，向正常的 `POST /api/v1/chat/completions` 发送 `ui_action`。其中包含 `source_message_id`、`card_id`、`component_id`、事件 `name`、`context` 和已确认的 `state_revision`。网关从已存卡片解析事件及绑定值，并核对来源分支。上例的事件名为 `read_together`，组件 ID 为 `share`。
3. **回图或更新原卡。** 画布按钮用 `serai_submit_image`，把点击时的 PNG 上传，随同 `attachment_ids` 和 `ui_action.card_revision` 发回。AI 可以读图回复；要更新来源卡，则在随后的 Express 块中沿用原 `surface` ID，修改已有节点或数据路径。[动作接口](chat-middleware/api/v1/chat.py) · [画布提交用例](chat-middleware/tests/test_chat_api.py)

使用已有附件服务时，将 `resolve_attachments(request, conversation_id, ids)` 传给 `create_app`。它校验附件归属，按请求顺序返回包含 `id`、`kind`、`mime_type` 和图片地址的记录。客户端可沿用自己的上传和朗读接口，也可传入异步回调 `upload(request, file)` 和 `speak(request, text, language)`，分别挂载 `/api/v1/upload` 和 `/api/v1/voice/card-speech`。这两个回调使用宿主的鉴权，前者返回附件记录，后者返回 MP3 字节。设备的系统朗读直接在本地执行。

接入时可以依次试三件事：让「一起读」出现在流式正文中，输入一句话后重开聊天，再点击按钮确认 AI 读到刚才那句原文。这样一次就走过了显示、保存和回传三条路径。[流式与位置用例](chat-middleware/tests/test_inline_ui.py) · [完整聊天回合用例](chat-middleware/tests/test_chat_api.py)

## 字体与美化开关

**正文字体由接入的应用决定。** 默认使用系统字体。聊天应用如果有自己的正文字体，在创建卡片之前把 `InlineCardType.bodyFontName` 设为宿主已注册字体的 PostScript 名称。标题、指标和注释保留各自的字号层次，并随系统辅助字号缩放。[字体入口](MiaoChat/Sources/MiaoChat/InlineCardTokens.swift)

**serai intelligentUI 美化默认开启。** 这是编译选项。它控制卡面的明暗与分组配色、标题字重、间距、按钮外观等，两种外观共用同一份卡片数据和交互逻辑。

| 想使用的外观 | 在编译卡片源码的 target 中设置 |
| --- | --- |
| serai intelligentUI 美化 | 使用默认设置。若之前关过，移除 `SERAI_UNPOLISHED_CARDS` 并重新构建。 |
| 基础外观 | 在 `MiaoChat/Package.swift` 中给 **IntelligentUI 库 target** 的 `swiftSettings` 加上 `.define("SERAI_UNPOLISHED_CARDS")` 并重新构建。本地也可以直接运行 `swift run -Xswiftc -DSERAI_UNPOLISHED_CARDS IntelligentUIDemo` 比较两种外观。 |

## 致谢

特别感谢 [A2UI](https://github.com/a2ui-project/a2ui) 的作者和贡献者。serai intelligentUI 用 A2UI Express 把 AI 写的界面编译成组件，再通过 A2UI 的 SwiftUI 渲染器把它们显示在聊天里。沿着上游提供的目录扩展接口，我们加入了自己的图表、表格和页面布局。

也感谢下面几个项目的维护者。卡片能在设备上运行 AI 写的小程序，用的是 [QuickJS](https://bellard.org/quickjs/)；普通 SVG 插画由 [SwiftDraw](https://github.com/swhitty/SwiftDraw) 绘制。在原聊天宿主中，[ChatLayout](MiaoChat/Vendor/ChatLayout/README.md) 负责 iOS 消息列表的排版，[SwiftStreamingMarkdown](MiaoChat/Vendor/SwiftStreamingMarkdown/README.md) 让卡片前后的正文能边生成边显示。
