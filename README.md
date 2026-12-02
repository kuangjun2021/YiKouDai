# LiveTranslatePocket（译口袋）项目交接记录

> 写给下一次打开这个目录的人（包括我自己）。先读这份，再动手。
> 创建：2026-11-30 18:42  
> 当前状态：**只有本文件，项目目录还是空的，没有代码、没有 Xcode 工程。**

## 1. 这个项目是什么

**LiveTranslatePocket**（中文名：译口袋）是一个 **iPhone 客户端**，不是新的翻译后端。

目标形态：

```
iPhone 麦克风
   → 16 kHz PCM
   → 远程 LiveTranslate Pro API（/v1/asr WebSocket）
   → 远程翻译（/v1/translate）
   → 远程 TTS（/v1/tts）
   → 手机播放 + 屏幕显示字幕
```

后端继续使用现有的 `D:\LiveTranslatePro`，本项目不复制、不修改后端代码。

## 2. 明确边界（避免走偏）

- **不做手机本地 ASR/翻译/TTS 模型。** Qwen3-ASR、Index、TTS 模型和显存需求远超 iPhone；硬塞只能换小模型，效果和速度都不是现在这套。
- **普通 IPA 抓不到微信通话音频。** iOS 沙盒不允许普通 App 截获其他 App 的通话声音。要继续做微信通话字幕，必须走 **CallCaption 越狱插件** 那条线，不是这个普通 App。
- **不把 MY-002 的 Key 打进 IPA。** MY-002 目前带 `upgrade`、`restart`、`models`、`knowledge_edit` 等高权限，只能用于开发机调试；手机端要单独建一个低权限 Key。
- **不改现有 Pro、不改 CallCaption。** 新项目隔离在 `D:\LiveTranslatePocket`。
- **后端 API 不变。** 先做客户端，后端只按需加接口，不能为了客户端重写后端。

## 3. 现有后端事实（2026-11-30）

- 源码：`D:\LiveTranslatePro`
- 远端版本：**1.4.8**
- 远端地址：`https://livetranslatepro.szfreeusers.com`
  - 注意：`https://trans.szfreeusers.com` 对 MY-002 的 Key 目前返回 403，先不要用新域名做客户端。
- ASR：CapsWriter + `realtime=off`，引擎 6026 running
- 远程 API：

| 用途 | 方法 | 说明 |
|---|---|---|
| 健康检查 | `GET /v1/health` | 需要 `X-API-Key` |
| 配置 | `GET /v1/config` | 语言、音色、限制 |
| 实时识别 | `WebSocket /v1/asr` | 先发 auth，再 start，发二进制音频包 |
| 翻译 | `POST /v1/translate` | JSON 进 JSON 出 |
| TTS | `POST /v1/tts` | 返回音频 |
| 会话/权限 | `GET /v1/session/status` | 当前 Key 的用量和权限 |

### WebSocket 识别协议（客户端必须照这个来）

1. 连接 `wss://livetranslatepro.szfreeusers.com/v1/asr`
2. 发第一条文本消息：
   ```json
   {"type":"auth","key":"<PHONE_KEY>","client":"<设备名>"}
   ```
3. 等服务端 `hello` / `ready`
4. 发：
   ```json
   {"type":"start"}
   ```
5. 发二进制音频包，每包结构：
   ```
   4 字节小端 metadata 长度
   + UTF-8 JSON metadata
   + PCM s16le 音频
   ```
   metadata 示例：
   ```json
   {"sampleRate":16000,"channels":1,"format":"pcm_s16le","frames":320,"sentAt":123.45}
   ```
6. 每包 20ms（320 帧，16kHz）；实时使用按真实时间发，不要一次性灌完。
7. 结束发：
   ```json
   {"type":"stop"}
   ```
8. 收 `final` 消息，取 `text` / `displayText`。

> 参考实现：`D:\LiveTranslatePro\server\api_server.py` 的 `_transcribe_pcm()` 和 `/v1/asr` 桥接；前端 `D:\LiveTranslatePro\client_ui\index.html` 的 `encodePacket()` / `sendManualVoiceAudio()`。

## 4. 延迟基线（2026-11-30 实测）

同一段 5.287 秒中文，5 轮：

- CapsWriter 本机：中位 **766 ms**
- LiveTranslate Pro 远程 API：中位 **896 ms**
- 差约 **130 ms**，主要是跨境网络和远程转发；模型同源。

结论：远程方案可用，不要为了这 0.1 秒改架构。详细记录：`D:\LiveTranslatePro\docs\bench-asr-speed-20261130.md`

## 5. 项目目录约定

- 项目根：`D:\LiveTranslatePocket`
- 后端：`D:\LiveTranslatePro`（只读参考/调用，不修改）
- 旧 PC 本机版：`D:\LiveTranslate`（不要动）
- 手机插件 CallCaption：`D:\shoujichajian\CallCaption`（越狱插件，和本项目不是一条线）
- 本机没有 Xcode；原生 iOS App 需要 macOS/Xcode，或走 GitHub Actions 的 macOS runner。CallCaption 的 Theos/CI 只适用于越狱插件，不直接适用于普通 App。

## 6. 下一步（按顺序）

1. **确认构建路径**：Mac + Xcode，或 GitHub Actions macOS runner；先不要在本机硬凑。
2. **搭最小 SwiftUI 工程**：一个页面，Start/Stop，语言选择，字幕区。
3. **接远程 ASR**：`AVAudioEngine` 采集 16k 单声道 → `URLSessionWebSocketTask` → 按上面协议发包 → 收 `final`。
4. **接翻译和 TTS**：`/v1/translate` 显示译文；`/v1/tts` 播放。
5. **建手机专用 Key**：只给 `asr` / `translate` / `tts`，不要 `upgrade` / `restart` / `models` / `knowledge_edit`；Key 放 Keychain，不进源码、不进 IPA 明文。
6. **音频会话**：`AVAudioSession` 用 `playAndRecord` + voice processing/echo cancellation；外放时 TTS 容易回灌麦克风，优先耳机。
7. **真机验证**：先验证“手机说话→远程识别→翻译→TTS”，不碰微信通话。

## 7. 还没定的事（以后再定，不要现在猜）

- 交互是“按住说话”还是“一直开着”
- 目标语言/播报语言组合
- 是否需要历史记录、术语库
- 分发方式：TestFlight / TrollStore / 企业签 / 越狱插件
- 是否要后台音频；iOS 锁屏/后台会挂起，实际使用大概率要亮屏

## 8. 相关记录

- `D:\LiveTranslatePro\docs\bench-asr-speed-20261130.md` — 出字速度对比
- `D:\LiveTranslatePro\docs\cleanup-20261130.md` — 清理战场记录
- `D:\LiveTranslatePro\docs\capswriter-内置替换方案.md` — CapsWriter 内置方案
- `D:\LiveTranslatePro\docs\ops-capswriter-remote.md` — 远端运维
- `D:\LiveTranslatePro\docs\worklog-20261130-state-race.md` — 状态文件并发写修复

## 9. 一句话交接

**先做“手机麦克风 → 远程 Pro API → 字幕/TTS”的最小客户端；后端不动，Key 单独建，普通 IPA 不碰微信通话。**
