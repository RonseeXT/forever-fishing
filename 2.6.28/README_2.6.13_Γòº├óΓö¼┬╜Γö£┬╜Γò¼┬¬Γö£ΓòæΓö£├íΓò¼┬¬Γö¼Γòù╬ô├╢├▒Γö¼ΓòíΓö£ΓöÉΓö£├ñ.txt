WoWCombatBridge 2.6.14 - 无限服统一版
=====================================

本包包含一个 Windows 辅助程序和一个无限服插件：
- Windows_Helper：战斗连发、BGM、进程音频/钓鱼监控。
- Interface/AddOns/WoWCombatBridge：无限服插件，Interface 16001。

本版重点修正和明确了三项互相独立的按键设置：
1. 战斗连发发送键：在“战斗连发与 BGM”页设置，默认 G。
2. 钓鱼监控触发发送键：在“钓鱼 / 声音监控”页单独设置，默认 SPACE。
   普通声音跃升和 FishingSpace 三段信号使用钓鱼触发键，不会读取或修改连发发送键。
3. 钓鱼监控启停快捷键：默认 F9，可录制/更改，并可通过“启用钓鱼监控全局快捷键”
   勾选项独立开启或关闭。关闭快捷键后，仍可使用监控页的开始/停止按钮。

战斗宏启停快捷键默认 F8，与钓鱼监控 F9 独立，不能设置成相同组合。

安装：
1. 将 Windows_Helper 文件夹解压到普通目录，例如 D:\魔兽工具\Windows_Helper。
2. 保留现有 settings.json；首次运行 Start_WoWCombatBridge.bat 会建立 .venv 并安装依赖。
3. 将 Interface/AddOns/WoWCombatBridge 复制到无限服 _forever_\Interface\AddOns\WoWCombatBridge。
4. 禁用旧的独立 FishingSpace 插件，避免重复播放提示信号。

配置：
- settings.json 保存 Windows 端的连发按键、钓鱼触发按键、两套独立快捷键、音频阈值、
  检测点和 BGM 设置。
- 游戏内状态条、检测点、鱼竿提示设置继续保存在账号级 WoWCombatBridgeSharedDB。
- 默认钓鱼监控快捷键 F9：按一次启动进程音频监听，再按一次停止。
- 关闭“启用钓鱼监控全局快捷键”只禁用 F9 等全局开关，不禁用手动开始/停止按钮。

2.6.14 变更：
- 钓鱼监控自动检测魔兽世界窗口，不再要求用户手动选择客户端版本或窗口；优先使用当前前台的 WoW.exe / WoWB.exe 窗口，正式服与无限服均可。
- 钓鱼触发重复按键间隔改为毫秒（ms），输入方式与战斗连发一致，默认 97–128 ms；范围为 1–10000 ms。
- 旧 settings.json 中的 fishing_interval_min_s / fishing_interval_max_s 会自动换算为毫秒并迁移，不丢失旧间隔设定。

版本：Windows helper 2.6.14；无限服插件 Interface 16001。
已进行 Python 语法及包结构检查，尚未在实际 Windows/无限服环境实测。
