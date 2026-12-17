WoW Combat Bridge 2.6.28 更新说明
================================

1. 恢复旧版闲置超时触发：主手装备鱼竿、非战斗、非施法/引导、未移动、未输入文字且无拾取窗口时，首次等待指定秒数，之后按信号重发间隔播放 signal.ogg 三段专用提示；Windows 辅助程序识别后发送 1 次钓鱼触发键（默认 SPACE）。
2. 保留 Forever Fishing 真实鱼漂音效包络识别，四份 OGG 模板仍可用；两条触发路径并行运行。
3. 三段专用信号会从真实鱼漂样本匹配中排除，避免把插件自身信号误判为上钩声。
4. ProcessAudioCapture 改为不传入 Python 音频回调；辅助程序以 50 Hz 轮询进程级音量并生成匹配曲线。音频来源是所选魔兽进程的 WASAPI process loopback 输出，不是麦克风输入。
5. 保留 2.6.27 的鱼竿识别、自动搜索/重连、自动前进、BGM、连发及 settings.json 兼容。

升级时替换 Interface/AddOns/WoWCombatBridge 与 Windows_Helper 程序文件。请退出游戏和辅助程序后再覆盖。保留 Windows_Helper/settings.json 与 .venv 文件夹。
