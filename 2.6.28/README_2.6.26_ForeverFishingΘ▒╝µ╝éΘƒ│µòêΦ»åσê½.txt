WoWCombatBridge 2.6.26 - Forever Fishing 鱼漂音效识别
====================================================

本版新增：
1. 新增默认的“鱼漂音效识别（Forever Fishing 推荐）”模式，保留“普通音量触发（备用）”。
2. 加入 FishBite.ogg、FishingBobber_ver2_1.ogg、FishingBobber_ver2_2.ogg、FishingBobber_ver2_3.ogg 四份模板。
3. 插件只在自身鱼竿已抛出、等待鱼漂上钩、非战斗、无聊天输入、未移动/施法/拾取时，通过青色检测点报告“自己的鱼漂等待阶段”。
4. Windows 程序只在该状态期间比对游戏进程音频包络，必须同时满足样本匹配分数和相对背景音量优势后才发送一次 SPACE（或自定义键）。
5. 删除插件旧的三段合成提示音播放，避免识别器把插件自己的提示音误当成真实上钩音效。
6. 新增包络匹配阈值（默认 0.86）和最低音量优势（默认 9 dB）设置；普通音量模式仍可切换。
7. 保留原来的 .venv、settings.json、W 长按持续前进和 root.title("BGM") 设置；不需要重新安装依赖。

升级：退出游戏和辅助程序，覆盖 Windows_Helper 与 Interface/AddOns/WoWCombatBridge 文件；保留旧 settings.json 和 .venv。

注意：ProcessAudioCapture 当前向 Python 提供每个音频包的 RMS dB 回调，因此本版使用时间包络匹配，不是完整频谱分析，也不具备音源分离能力。Forever Fishing 对自身鱼漂声音的增强和压低其他声音有助于过滤其他玩家，但若其他玩家在自己的等待窗口内播放非常相似且足够响亮的音效，仍可能误判。首次建议开启测试模式，确认日志后再实际发送按键。
