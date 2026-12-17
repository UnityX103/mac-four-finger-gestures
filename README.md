# 触摸板快捷操作

独立的原生 macOS 菜单栏应用，支持**三指**或**四指**触控板快捷操作（不再依赖 Hammerspoon 或 Karabiner-Elements）。应用提供「按下 / 抬起 / 下滑」三个独立钩子，可在界面中自由录制或清除快捷键，并支持外接/内置触控板断联重连后的自动恢复。

## 手势与钩子

「手势指数量」同时作用于三个钩子，可在应用设置窗口中随时切换**三指**或**四指**（默认四指；若系统手势使用四指，可将本应用设为三指）。

| 钩子 | 触发时机 | 默认快捷键 |
| --- | --- | --- |
| 按下 | 实体点击与所选指数量重合，允许分批放手指或先压住再补足指数量 | 按住左 Option + 左 Shift + 反引号物理键 |
| 抬起 | 按下手势的最后一根手指离开触控板 | 未设置 |
| 下滑 | 用所选指数量轻触向下滑动，每次手势触发一次（三指下滑在手指全部离开后触发） | Return |

### 行为说明

- **按住与释放**：勾选「按下快捷键保持到最后一指离开」时，松开所有手指会先释放按住的组合键，再发送抬起钩子的快捷键；取消勾选则改为单次触发。只需抬起钩子时，可以清除按下快捷键。
- **手势隔离与防误触**：轻触下滑只触发下滑；先用一指实体压下时，原应用仍会收到普通点击；三指及以上触控操作会自动屏蔽伴随的页面滚动及惯性滚动，避免误滚。
- **断联重连自动恢复**：通过 IOKit 监听 `AppleMultitouchDevice` 设备上下线事件，并周期性核对设备连接快照与运行状态。蓝牙/有线妙控板断开再重连、充电切换连接方式、系统休眠唤醒或用户会话切换后，应用会自动重新挂载触控板监听，无需手动暂停再启用；断联时会自动释放已按住的快捷键，防止按键粘滞。

## 使用与分发

1. 将构建生成的 `触摸板快捷操作.app` 放到 `/Applications/触摸板快捷操作.app` 并打开（应用常驻菜单栏）。
2. 首次使用时点击「授权引导…」，将系统设置窗口右下角浮窗里的 App 卡片拖入「系统设置 → 隐私与安全性 → 辅助功能」列表，再打开旁边的开关（也可以点击列表下方的「＋」手动添加）。
3. 在设置窗口中选择**三指**或**四指**，并为各钩子录制所需快捷键。如曾使用旧版 Hammerspoon 脚本，请先停用旧配置，避免同一次手势重复触发。

应用运行仅依赖 macOS 自带系统框架，手势识别与按键发送均在本地完成。分发时可将 `触摸板快捷操作.app` 与 `使用说明.txt` 一起打包为 ZIP。默认构建使用 ad hoc 签名，适合本机试用和手动分享；正式公开分发需要 Developer ID Application 证书和 Apple 公证。 [Apple 分发说明](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## 构建与检查

需要 macOS 13.0+ 与 Xcode 命令行工具，在项目根目录执行：

```bash
./build.sh
"./触摸板快捷操作.app/Contents/MacOS/FourFingerGestures" --self-test
"./触摸板快捷操作.app/Contents/MacOS/FourFingerGestures" --probe-trackpad
```

- 默认输出包含 `arm64` 与 `x86_64` 的通用二进制（部署目标 macOS 13.0），可通过环境变量 `GESTURES_SIGNING_IDENTITY` 指定本地签名身份。
- `--self-test` 运行内置单元测试（覆盖三指/四指手势状态机、多指滚动屏蔽、断联重连检测、快捷键持久化、权限拖拽与浮窗定位）。
- `--probe-trackpad` 实测本机触控板监听、热插拔监视与健康检查。

## 致谢与兼容说明

- 触点与方向来自 macOS 私有框架 `MultitouchSupport`，系统大版本更新可能影响兼容性；ABI 参考 [MiddleClick 的 MultitouchSupport 声明](https://github.com/artginzburg/MiddleClick/blob/main/MoreTouch/Sources/MultitouchSupport/MultitouchSupport.h)。
- 授权浮窗与拖拽卡片基于 [PermissionFlow 模板](https://github.com/jaywcjlove/PermissionFlow/tree/65434c9ae04dba97cf52c1dffbe3e4e62b547c82/Sources/PermissionFlow/UI) 改编，MIT 许可见 [ThirdParty/PermissionFlow-LICENSE.txt](ThirdParty/PermissionFlow-LICENSE.txt)。
