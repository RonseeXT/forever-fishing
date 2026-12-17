WoWCombatBridge 2.6.26 - 无限服插件
=================================

安装目录：_forever_\Interface\AddOns\WoWCombatBridge\
TOC Interface：16001

本版本负责发布“自身鱼漂等待状态”，Windows 辅助程序负责对魔兽进程音频进行鱼漂上钩声音模板匹配。

钓鱼识别协作方式：
- Windows 辅助程序开启钓鱼监控后，会通过 Ctrl+Alt+Shift+F7 通知插件。
- 插件确认主手/副手装备的是任意类型鱼竿（按武器类别、子类别和本地化物品类型识别，不限定具体物品 ID）、完成抛竿、等待延迟到期，并且玩家未战斗、未移动、未继续施法/引导、未输入文字、未打开拾取界面时，把独立检测点变为青色。
- 青色只表示“自己的鱼竿正在等待上钩”，不是已经检测到鱼上钩。Windows 程序仅在青色状态中匹配真实游戏音效。
- 玩家开始拾取、重新抛竿、进入战斗、输入文字、移动、卸下鱼竿或关闭监控时，插件撤销青色状态。
- 插件不再播放旧版 FishingSpace 三段合成提示音，避免污染实际游戏声音识别。signal.ogg 保留作旧包兼容资源，但 2.6.26 不会调用它。

游戏内选项：ESC -> 选项 -> 插件 -> WoWCombatBridge，或输入 /wcb config。可以启用/停用鱼漂等待状态检测，并设置抛竿后首次等待时间（0.5–60 秒）。旧版 FishingSpaceDB 中的 delay/repeatInterval 仍会迁移；repeatInterval 为兼容旧设置而保留，2.6.26 音效识别不再使用提示音重发间隔。

常用命令：
/wcb config
/wcb fishing status
/wcb fishing on
/wcb fishing off
/wcb help

本插件按 Interface 16001 打包；若无限服客户端更新导致接口号变化，请按实际客户端版本调整 TOC Interface。尚未在用户游戏客户端实机验证。

2.6.28 鱼竿识别修复：不再依赖单个鱼竿物品 ID；优先识别 Weapon(2)/Fishing Pole(20)，并增加本地化子类型、物品名称/链接备用判断。
排查命令：/wcb fishing status；会显示鱼竿是否识别及识别到的装备栏位置。注意：只识别已装备的鱼竿，不把背包中未装备的鱼竿视为正在钓鱼。

2.6.28：恢复 signal.ogg 三段提示音发送。首次静止等待时间到达后，按可配置重发间隔重复播放；同时继续发布青色等待状态供 Windows 辅助程序匹配 Forever Fishing 真实上钩音效。
