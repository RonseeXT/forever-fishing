WoWCombatBridge 2.6.27 - 全部鱼竿识别修复

本次只调整插件的鱼竿识别，不改变 Windows 辅助程序的音效识别算法。
1. 不按具体鱼竿物品 ID 白名单判断。
2. 优先按 Weapon(2) / Fishing Pole(20) 识别，覆盖所有同类别鱼竿。
3. 增加英文/中文物品子类型和物品名称备用识别。
4. 主手（16）和副手（17）均检查；当前 WoW Forever 收录鱼竿均为双手装备，正常在主手。
5. /wcb fishing status 会显示鱼竿是否识别以及所在装备栏。
注意：仅判断已装备的鱼竿，不判断背包中未装备的鱼竿。

升级：退出游戏后覆盖 Interface/AddOns/WoWCombatBridge 文件夹即可。Windows_Helper、.venv、settings.json 无需更改。
当前未在实际游戏客户端实测。
