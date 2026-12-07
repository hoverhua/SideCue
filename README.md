# SideCue · 言伴

言伴是 Mac、iPhone 和 iPad 上的实时对话笔记工具。它把双方的话转成文字，在对方追问时结合你刚才实际说过的内容给出回答提示。会后可以逐句回看原话、当时的提示和整场对话的复盘。

## 第一次使用

1. 打开「体验示例」，可以用「Kafka 高可用」或「支付事件平台设计」体验连续追问，无需账号或密钥。
2. 进行真实对话前，请先取得参与者同意。点「开始聆听」，按需填写讨论背景或加入 TXT、Markdown、DOCX、带文字层的 PDF，再点「开始收音」。
3. 本机即可转写。需要在线回答和复盘时，在设置中连接自己的服务、测试密钥，并开启「允许发送会话文本」。使用费用由你和所选服务结算。

Mac 可以分别录入系统通话音频和麦克风，也可以用一个麦克风记录面对面对话。iPhone 和 iPad 使用麦克风，支持本机普通话转写、声纹识别和手动切换发言人。收音前后都可以回看参考资料。

## 在 Mac 上构建

使用 macOS 和 Xcode 26 或更新版本，安装对应的命令行工具。Mac 版支持 macOS 14 及以上版本。

```bash
bash scripts/build-app.sh
open dist/SideCue.app
```

完整构建会从上游下载说话人识别组件。若只想先体验转写和手动区分发言人，运行 `bash scripts/build-app.sh --lite`。脚本默认生成供本机运行的签名应用，`--dmg` 可同时生成磁盘映像。

## 在 iPhone 或 iPad 上构建

需要安装 iOS SDK 的 Xcode 26 或更新版本，App 支持 iOS / iPadOS 17 及以上版本。

```bash
bash scripts/prepare-ios.sh
open iOS/SideCue.xcodeproj
```

首次准备会从上游下载约 186 MiB 的语音框架与资源，逐项核对 SHA-256 并缓存在 `.build/`。在 Xcode 选择 **SideCue** scheme 和 iPhone 或 iPad 模拟器，点击 Run。安装到自己的设备时，在应用 target 的 **Signing & Capabilities** 中选择自己的开发团队，并将 Bundle Identifier 改为自己可签名的标识。

## 测试

在仓库根目录运行 `swift test` 执行 Mac 测试。要验证本机说话人识别，可先运行 `bash scripts/prepare-voice.sh`，再执行 `SIDECUE_TEST_VOICE=1 swift test --filter RoomVoiceTests`。

iOS 的语音回归测试使用本地生成的测试音频。准备好 macOS 的 Samantha、Tingting、Eddy（简体普通话）和 Meijia（台湾中文）朗读声线后，在仓库根目录运行以下命令，再选一个 iOS 模拟器，在 Xcode 中执行 Product → Test。

```bash
python3 scripts/prepare-ios-test-audio.py
```

## 数据与可选服务

录音在设备上转写，言伴只保存会话文字、参考资料、发言人标记和提示。开启在线功能后，设备会把所需的对话文字、背景和文件摘录直接发送给你选择的服务。密钥保存在本机钥匙串。你可以在 App 中删除会话或清除声纹。[数据处理说明](iOS/UI/PrivacyPolicy.html)

iOS 默认采用内置示例。自托管公开示例时，运行 `python3 backend/server.py`，可从本机的 `http://127.0.0.1:8796/v1/examples.json` 查看示例目录。给该目录配置 HTTPS 后，在应用 target 的 `SIDECUE_EXAMPLES_BASE_URL` 中填写站点基地址。App 只在打开「体验示例」时读取目录，离线时仍可阅读内置示例。

## 许可证与致谢

项目源码的使用条件见 [LICENSE](LICENSE)。语音框架及资源由构建脚本从各自的上游下载，许可证和声明见 [Packaging/Voice](Packaging/Voice/) 与 [iOS 语音资源声明](iOS/Audio/Mandarin-NOTICE.txt)。

- 设备端中英双语转写使用 X-ASR 流式转写权重，由 sherpa-onnx 提供 ONNX 版本。[X-ASR](https://huggingface.co/GilgameshWind/X-ASR-zh-en) · [sherpa-onnx 模型说明](https://k2-fsa.github.io/sherpa/onnx/x-asr/index.html)
- 面对面发言人识别使用 3D-Speaker 的 CAM++。语音运行时使用 sherpa-onnx 和 ONNX Runtime。[CAM++](https://modelscope.cn/models/iic/speech_campplus_sv_zh_en_16k-common_advanced) · [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)
- Mac 的双路收音和停顿检测参考了 [NexQ](https://github.com/naxhq/NexQ)。
