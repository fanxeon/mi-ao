<!-- Copyright (c) 2026 FanXeon@Poemcoder with Codex -->

# 3 分钟快速开始

[English](QUICKSTART_EN.md) · [返回首页](../README.md)

## 准备

- macOS 14 或更高版本；
- Xcode Command Line Tools 和 Homebrew；
- Codex macOS App；
- 一个 BLE 语音遥控器。

当前完整验证的设备是小米蓝牙遥控器 2 Pro（固件 2671）。其他设备先查看 [兼容性矩阵](COMPATIBILITY.md)。

## 1. 安装

```bash
git clone https://github.com/fanxeon/mi-ao.git
cd mi-ao
./scripts/setup.sh
```

安装结果：

- App：`~/Applications/米遥.app`
- Whisper 模型：`~/.cache/mi-ao/ggml-base.bin`
- 录音和转写：`~/Library/Application Support/mi-ao/recordings`
- 安装完成后自动打开：米遥设置向导

### 可选：换用更大更准的中文语音模型

默认的 `ggml-base.bin`（141 MB）体积小、速度快，但中文识别准确率有限。如果发现识别错误偏多，可以换用官方转换的 `ggml-large-v3-turbo-q5_0.bin`（547 MB，中文准确率显著提升，Apple Silicon 上仍有可用的速度）：

```bash
# 下载（需要能访问 huggingface.co）
hf download ggerganov/whisper.cpp ggml-large-v3-turbo-q5_0.bin --local-dir ~/.cache/mi-ao/models

# 方式一：命令行启动时指定
./scripts/start.sh --model ~/.cache/mi-ao/models/ggml-large-v3-turbo-q5_0.bin

# 方式二：直接替换默认路径的模型文件（图形界面启动也生效）
cp ~/.cache/mi-ao/models/ggml-large-v3-turbo-q5_0.bin ~/.cache/mi-ao/ggml-base.bin
```

这两个模型都在发行白名单（`Resources/WhisperModel.allowlist.sha256`）的 SHA-256 校验清单内，替换后可直接通过完整性校验，也不会被“修复安装”误覆盖。白名单之外的模型文件会被拒绝运行。

已安装 App 内置日常启动、安全停止、按键门禁、映射恢复和语音引擎修复组件。首次安装完成后，双击 `米遥.app` 的日常使用不依赖仓库继续保持原路径；但更新、重装和开发者诊断仍需要项目源码。

V2 会在安装更新前拒绝运行中 App，先校验分期 App 签名再原子替换，中途失败自动回滚。Whisper 模型下载到临时文件，只在固定 SHA-256 校验通过后替换。

项目当前采用本地构建和 ad-hoc 签名，不要从非官方来源下载所谓“免签名” DMG。

## 2. 在向导中配对遥控器

1. 在向导的“蓝牙权限”卡片完成授权，再点击“配对遥控器”；
2. 在小米蓝牙遥控器 2 Pro 上，**同时长按菜单键 + `HOME`**；
3. 遥控器出现在“附近设备”后松开按键，点击“连接”；
4. 等待它进入“我的设备”并显示“已连接”。

其他遥控器的配对键以设备说明书为准。如果找不到设备，或需要分清“系统已连接”和“米遥已就绪”，请按 [完整配对与连接指南](PAIRING.md) 操作。

回到向导的“权限与连接”，点击“扫描遥控器”查看真实 CoreBluetooth 结果。只有一支遥控器时可保持自动仲裁；多支或需固定时，在下拉框选择目标，UUID 会保存到私有偏好并优先重连。

## 3. 选择功能并完成真实检查

先选择“自动发送到 Codex”“启用遥控器按键控制”和可选的“登录时启动”。向导会显示 macOS 版本、本地语音引擎、米遥辅助功能、蓝牙权限、Codex 和启动组件，并给每项标注“必须”“当前功能必需”或“可选”。

默认完整模式需要辅助功能和 Codex；如果关闭自动发送与按键控制，两项会立即变为可选且不阻止启动。登录时启动永远可选。详细说明见 [权限与可选功能](PERMISSIONS.md)。

需要辅助功能时，只授权已安装的“米遥”，不要授权 `.build` 里的临时二进制。只有自动发送需要 Codex 输入区兼容；Codex 正在工作且缺少参数时，向导只提示，不会自动重启。

## 4A. 在向导中启动已验证的小米 2 Pro

点击“连接遥控器并开始”。向导调用 App 内置、与 `./scripts/start.sh` 同源的真实启动门禁；成功后会明确显示“米遥已在菜单栏运行”，点击“完成”后向导退出，米遥状态图标留在菜单栏。

第一次成功启动会把功能选择保存到 `preferences.json`。以后双击 App，或由可选登录项启动时，都会使用同一份设置和同一条启动门禁；失败时重新打开向导。

点击菜单栏图标，等待状态显示：

```text
桥接已就绪：按遥控器语音键开始说话
```

就可以按住说话、说完松手。米遥会激活 Codex，只在辅助功能树确认唯一可用输入区时粘贴并回车。面板同时提供聚焦 Codex、打开录音与文字记录、设置与诊断、安全退出并恢复遥控器。

## 4B. 接入其他遥控器

先扫描：

```bash
./scripts/capture.sh --scan-seconds 30
```

记下终端中的 macOS peripheral UUID，然后采集：

```bash
./scripts/capture.sh --identifier <UUID> --capture-seconds 60 --debug
```

在 60 秒内测试短按、按住说话后松手、第二次按键和静音。报告保存在：

```text
~/Library/Application Support/mi-ao/captures
```

报告默认脱敏设备 UUID 和名称，但 `events.jsonl` 可能仍含原始设备数据。分享前必须人工复核。完整流程见 [真机 Bring-up](HARDWARE_BRINGUP.md)。

## 5. 命令行备用入口与默认指针套装

小米蓝牙遥控器 2 Pro 固件 2671 已内置十二键真机档案，首次安装不需要重新校准。若不使用向导，可直接运行同一入口：

```bash
./scripts/start.sh
```

后台启动脚本会先执行 `check-buttons`。只有辅助功能权限和按键运行时都可用时，才会从同一份硬件档案生成并应用系统中性映射；检查失败时系统保持原状。启动后在菜单栏查看搜索、连接、录音、后台转写和发送状态。

如果 Codex 尚未运行，`start.sh` 会自动用本次进程兼容参数启动它；如果 Codex 已经在工作但缺少该参数，米遥会在修改映射前退出并提示，绝不会擅自重启 Codex。

如果同型号按键结果与文档不符、固件不同，或你要为其他遥控器建立档案，再停止米遥并运行校准：

```bash
./scripts/debug-buttons.sh \
  --name "小米蓝牙语音遥控器" \
  --preset pointer
```

本地确认结果会按时间覆盖内置基线。显式标记未观察到、缺少必需按钮或出现重复 Usage 时，米遥会拒绝接管按键并保持系统映射不变，不会悄悄退回可能错误的内置键码。

只复测某一个键时可使用 `--button tv` 或 `--button power`。小米 2 Pro 固件 2671 的已验证值是 `TV=0x07/0x35`、电源 `0x07/0x66`；其他遥控器若没有 HID 事件、只发红外信号，则无法由 Mac 映射。

四个方向已验证直接光标定位与真实坐标移动；模式切换和电源动作逐项验收完成前，整套按键模式仍是 implementation preview。需要完全禁用实体按键动作时增加 `--no-buttons`。脚本不会覆盖已有的用户级 `UserKeyMapping`，退出时自动恢复。完整映射表和 macOS 事件过滤边界见 [按键预设与默认指针模式](BUTTON_PRESETS.md)。

## 常用选项

```bash
# 只转写，不发送给 Codex
./scripts/run.sh --name "<设备名>" --no-submit

# 覆盖 Whisper 术语提示
./scripts/run.sh --name "<设备名>" --prompt "米遥。Codex。你的项目术语。"

# 打印原始 GATT 数据，仅用于调试
./scripts/run.sh --name "<设备名>" --debug

# 明确只使用语音链路
./scripts/run.sh --name "<设备名>" --no-buttons
```

## 验证、停止和卸载

```bash
./scripts/verify-install.sh
```

- 停止当前桥接：菜单栏选择“安全退出并恢复遥控器”，或运行 `./scripts/stop.sh`。
- 卸载 App 但保留模型和录音：`./scripts/uninstall.sh`
- 删除所有本地数据：`./scripts/uninstall.sh --all-data`

安装完成后请继续阅读 [完整使用说明](USAGE.md)；遇到问题查看 [故障排查](TROUBLESHOOTING.md)。
