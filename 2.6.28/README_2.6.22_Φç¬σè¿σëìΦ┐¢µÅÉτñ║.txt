WoWCombatBridge 2.6.22 更新说明

新增自动前进成功提示：
1. W 长按达到设定时间后，程序通过 SendInput 发送你配置的“切换自动奔跑”按键（默认反斜杠 \\）。
2. 只有该按键 SendInput 返回成功后，程序才继续发送插件内部通知 Ctrl+Alt+Shift+F8。
3. 插件收到通知后，在屏幕中央短暂显示“自动前进已开启”。
4. 该提示是“触发键已提交”的确认；插件无法直接读取 WoW 内置自动奔跑开关状态。
5. 若 Ctrl+Alt+Shift+F8 已被其他动作占用，插件不会覆盖原绑定；请在游戏聊天框输入 /wcb bindings 检查。

升级：覆盖 Windows_Helper 和 Interface/AddOns/WoWCombatBridge 对应文件；保留原 settings.json 与 .venv。Python 依赖未变化。
