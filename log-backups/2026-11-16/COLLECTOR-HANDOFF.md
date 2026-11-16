# 采集框阶段收尾

按用户 2026-09-08 最新要求，采集框本轮停止扩展，优先完善新手教程。

- 当前源码包含紧凑双栏采集面板、按每次拖动的原生鼠标位置定位、会话去重和松手入库。
- 扩展 0.3.4 增加实际 drop 事件作为原生 mouseUp 丢失时的入库兜底；Escape/dragend 不视为成功投放。
- 自动测试通过；Safari 最新扩展的完整真实拖动验收尚未完成。因此不宣称采集框全流程已经验收。
- 没有替换用户正在运行的正式应用。
- 实机验收补查：Safari 已载入本地测试页，隔离应用与 HTTP 服务均经进程检查确认运行；重新聚焦后两次自动拖动均返回 `noWindowsAvailable`。隔离库索引未变，采集面板快照未生成，不能视为成功。剩余真实拖动验收需要可用的原生拖动控制，或用户手动拖图反馈。

## 教程示例素材

`Sources/EagleReplica/Resources/tutorial-orange.png` 使用内置 imagegen 生成。

提示词：Use case: photorealistic-natural. Asset type: original sample photograph for a designer's inspiration library and browser drag-to-import testing. Create one beautiful square editorial still-life photograph of a single ripe orange on a pale blue ceramic plate beside a sunlit window. Natural warm daylight, tactile peel and ceramic detail, restrained composition, gentle real shadows, photographic realism. No text, no watermark, no logos.

教程允许用户主动添加示例，走正常本地导入与精确去重流程，不在启动时强行写入正式库。
