# 阅读菜单与排版移植

规格：joestar817/legado_NG `53a8aa68740d5078a812e29f34019584d61b6b49`。
基线：novel-sound `a7994e27761d6c4d4598d9db3eb6296749cc7618`。
版本冻结 `1.0.207+212`。不新增或修改测试；仅在真实路径验收通过后开草稿 PR，不合并。

## 实施前固定的单位契约

| legado 原值 | 应用内部／Flutter | 编辑与导入出口 |
| --- | --- | --- |
| 正文字号 sp | 逻辑字号，交给 TextScaler 缩放 | 5–50，步1；保留用户现存字号 |
| `letterSpacing` em | em × 当前正文或标题字号 = logical px | −0.5…0.5，步0.01；现有 px 值先除以字号 |
| `paragraphSpacing` 0–20 | 测量正文字符字高 × 原值 / 10 = logical px | UI 0…2，步0.1；旧像素距转换为比例 |
| `titleSize` 相对增量 | 正文字号 + 0…20 = 绝对逻辑字号 | 旧绝对字号减正文，截到0…20；正文变更后重新求绝对值 |
| `lineSpacingExtra` 0–20 | 原值 / 10 = TextStyle.height | UI 显示 height−1；不复制原始整数 |
| `titleLineSpacingExtra` 0–100 | 原值 / 10 = 标题行高系数 | UI 0…10，步0.1 |
| dp 边距／下划线 | logical px | 按原范围步1；不是物理屏幕像素 |
| 双页枚举0/1/2/3 | 单页／双页／横屏双页／平板或横屏双页 | 显式映射，滚动模式维持单栏 |

## 所有权与阶段

非 EPUB 正文继续在现有 Flutter 排版／锚点管线上扩展。EPUB 原书排版涉及独立渲染及位置投影，已触发用户规定的停止条件；评估见 [epub-assessment.md](epub-assessment.md)，未获确认前不接通或重写该管线。

1. 数据与排版：`ReaderPreferences` 的新增预设属性统一放入 `style: ReaderConfigValues`；旧能力继续通过现有强类型属性访问。预设列表及书级容器独立保存。保留主题切换共用布局、图片遮罩等现有行为。
2. 菜单与悬浮：10候选默认4格，最多8格；搜索／替换／本章校对保留独立快捷区，顶栏和档案布局保留。全局菜单对象集中存储28个全局偏好，不为单项增加SP键。
3. 高级样式：页眉页脚、整行线、全局规则文件、预设规则绑定。图片占用正文高度，走排版重算与源偏移恢复。
4. 内容／人物／AI／EPUB：书级内容对象，人物资料与独立标记对象，AI能力入口，EPUB每书hash键。
5. MuMu验收：逐阶段改前改后截屏；数值、独立标题、分段、页眉页脚图片各验分页及源锚点。只截屏，不录屏。

恢复当前预设仅恢复选中预设；恢复全部预设重建默认预设集合和选择态。均不删除人物、规则、书籍、全局偏好或本书已保存的独立样式。

不移植 `shareLayout`、旧 `Config.highlightRules` 或无有效读取的 `readFloatingFollowAppNight`。

## 验收与清理记录（实施中补全）

MuMu serial `127.0.0.1:16384`。原设置：`screen_off_timeout=60000`，`accelerometer_rotation=1`。
原安装包：`com.fqapp.fqapp.mod.debug`、`com.fqapp.fqapp.mod`。
截图目录：`%TEMP%/reader-port-evidence-20261207`。

## 2026-12-07 续接记录

### 1. 变更摘要（分阶段）

| 阶段 | 本轮改动与当前状态 | 主要文件／定位符号 |
| --- | --- | --- |
| 先保存全部原有工作 | 已创建并推送 `reader-port-wip`，保存提交 `3a55617829ed34c7032fc8896e6083d74b721b19`；79 文件，未包含测试改动。后续修复另行提交，不把保存快照称为功能交付。 | 分支 `reader-port-wip` |
| 先跑通编译 | 修正缺失的正文编辑／前后段入口、对 void 的 await、选文动作非穷尽 switch。首个及合并 AI／插图接线后的 ARM64 debug APK 均构建成功；最后复核也无静态问题。构建结果不等于功能验收。 | `reader_page_configuration.dart`、`reader_page_selection.dart` |
| AI 请求、存储与展示 | 人物候选逐条审阅、编辑、确认保存；保留现有手工字段。场景图独立保存并接入正文、显示／隐藏、高度及图库落点。AI 朗读由应用级单例持有播放器，展示真实位置／时长，支持暂停、续播、拖动、停止及本机进度恢复。请求继续使用现有凭据、授权、预算预占／结算与账本；提供商真实请求尚未验收。 | `reader_ai_features.dart`、`reader_ai_narration.dart`、`reader_ai_features_sheet.dart`、`reader_chapter_layout.dart`、`reader_illustration.dart` |
| 数据与朗读修复 | 本地正文覆盖统一由 `ReaderStyleStore.chapterContentEdit` 解析；章节加载、搜索、迟到刷新、补图及跨章 TTS 优先消费。保存递增缓存版本，并停止同书旧 TTS。前后段复用当前 TTS，不再因导航重建引擎；目标偏移排除标题与图片，定位不依赖句高亮开关。 | `reader_style_store.dart`、`reader_page_chapter_loading.dart`、`system_tts.dart`、`audio_playback_scope.dart`、`reader_page_listening_launch.dart` |
| 插图重排一致性 | 图片只进入显示布局，源 block、源长度和段落 textId 保持稳定。场景变化保存源锚点；joined 邻章携带实际场景版本，滚入旧缓存会重建。段落划线与笔记定位统一使用稳定 ID。 | `reader_page_progress.dart`、`reader_page_joined_content.dart`、`reader_joined_scroll.dart`、`reader_page_selection.dart`、`reader_page_book_panel.dart` |
| EPUB 八开关 | 已有配置与 UI，没有真实原书渲染消费者。不可达原型不计完成；不注册插件或接通原型。Android 保留主要阅读能力估算 17–29 人日；明确缩减范围方案 8–14 人日，其他平台额外 12–25 人日。等待用户选择后才能继续。 | [EPUB 原书排版评估](epub-assessment.md) |
| 菜单、MuMu 与 PR | 选文搜索／替换／AI／浏览器／分享等入口已补穷尽分支及能力条件；字典无消费者则隐藏。完整菜单检查、逐阶段对照截图、持久化复开、分页及锚点验收未通过。验收门槛未达到，不开草稿 PR。 | `reader_page_selection.dart`、`reader_page_full_search.dart`、`reader_full_search_panel.dart` |

### 2. 清理项

- 删除阅读页只读取、没有消费者的 `_epubLayout` 字段和两处读取；不删除 EPUB 书级存储或设置界面。
- 移除 AI 面板独占播放器及关闭面板即销毁的路径；人物生成不再自动批量写库。
- 删除正文覆盖的重复 map 解析；搜索、刷新、TTS 共同使用 store getter。
- 划线保存／定位不再把插入图片后的显示序号当源段落身份。
- 移除 Flutter 自动加入、与任务无关的 `analysis_options.yaml` 排除项。版本声明仍为 `1.0.207+212`，测试资产未修改，未运行本地测试或全量套件。
- MuMu 收尾重新完整枚举 51 个已安装包，fqapp 为 0 项，无需再次执行卸载；再次核验灭屏 `60000`、自动旋转 `1`，无需写设置。关闭虚拟机及主界面后，Manager 返回 Android／进程均未启动。完整日志与包清单见下表。

### 3. 真实路径验证记录

**构建与静态检查只证明工程可编译或接线可分析，不作为功能验收证据。**

| 检查 | 记录与结论 |
| --- | --- |
| 首次成功构建 | `FQAPP_COEXIST=true`、`FQAPP_DEBUG_APPLICATION_ID_SUFFIX=.debug`；`flutter build apk --debug --no-pub --target-platform android-arm64 --split-per-abi` 返回 0。日志 `%TEMP%/reader-port-build-retry-20261207.log`，工具返回产物 `build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk`。该记录早于最终 AI 合并，不冒充最终复建。 |
| 首次合并静态检查 | `%TEMP%/reader-port-integrated-analyze-20261207.log`：1 unused-import warning、1 null-aware info；已去除无用 import，并继续修复与复核。 |
| 最终合并检查与复建 | 最终两处 info 已修复；`dart analyze lib/pages/reader_page.dart lib/services/reader_ai_features.dart lib/widgets/reader/reader_joined_scroll.dart` 返回 `No issues found!`。同一会话随后复建 APK，exit 0，Gradle 99.7 秒。日志 `%TEMP%/reader-port-reviewed-analyze-20261207.log`、`%TEMP%/reader-port-reviewed-build-20261207.log`。仅剩既有插件 KGP 迁移警告，没有编译错误。 |
| 版本及产物核对 | 基线和当前 `pubspec.yaml` 都为 `1.0.207+212`，`android/local.properties` 为 `flutter.versionCode=212`。`aapt dump badging` 得到 `com.fqapp.fqapp.mod.debug`、`versionName=1.0.207`、`versionCode=2212`；ARM64 split 使用 Flutter 的 ABI×1000+基础构建号规则，未改源码版本。最终产物仍为 `build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk`。没有安装此次新 APK。 |
| MuMu 真实状态 | ADB 曾显示 `offline`，后续连接失败或设备消失；Manager 返回过 `is_android_started=false`。曾恢复至启动完成，但后续会话仍不稳定，原因未确认。 |
| 截图与验收样本 | 已准备 6 章、每章 64 段、带唯一“锚点N-NNN”的本地 TXT，放在 Download。文件选择未成功完成，不计导入通过。`stage0-before.png` 是应用设置页，不是阅读页基线；没有合格的阅读页改前／改后截图。 |
| MuMu 最终清理（15:48） | ADB 完整枚举与复查均返回 51 个包、fqapp 0 项；`screen_off_timeout=60000`、`accelerometer_rotation=1` 各重复读取确认。`shutdown` 与 `main close` 均 exit 0；随后 `info --vmindex all` 的 `is_android_started/is_process_started/is_main` 均为 false。日志 `%TEMP%/reader-port-evidence-20261207/cleanup-confirmed-20261207.log`，完整清单 `packages-before-cleanup.txt`、`packages-after-cleanup.txt`。未改 VM CPU／内存设置，未录屏。 |
| 未执行的真实用户路径 | 未证实人物请求／候选保存、图像请求／正文展示、AI 音频实际播放／恢复、取消账本结算；未证实预设复开、独立标题、标题分段、页眉页脚图片占高、分页及源锚点保持。 |

### 4. 遗留风险与阻塞

1. **EPUB 渲染及源位置投影是最大移植量。** 按用户第 3 步要求，达到重写管线门槛即停下，先给工作量估算并等待确认。建议 Android、本地无 DRM 的可重排 EPUB 先行，保留 AI／替换／朗读／选择主路径；不默认采用有功能损失的缩减方案。
2. **AI 真实提供商与播放器路径仍需设备验收。** 静态上已接现有授权／预算／账本，但未确认实际服务商响应与取消后记账。图片和语音无对应费率时费用保持“未知”，不能宣称准确金额封顶。AI 语音不伪造句子或角色时间轴。
3. **排版与锚点验收尚未完成。** 独立标题、分段及页眉页脚图片会改可用高度；joined 缓存、正文图片与替换还会改变显示坐标，必须分别用源锚点、复开和真实截图验证。本轮仍是 WIP，未达到全量严格移植完成或开草稿 PR 的门槛。

构建协调：最后一轮构建结束后已通知 noble-sheep；其 #612 定向测试／二分也已报告结束。15:52–15:53 的全机进程检查未见活动 Flutter／Gradle／native 构建；仅有本工作区已于 15:43 标记 idle 的 Gradle daemon，以及前一天启动、父进程已不存在且无 CPU 增长的 shrewd-dingo 遗留 flutter_tester。未终止其他工作区进程，未改其工作树。检查记录 `%TEMP%/reader-port-prepush-process-check-20261207.json`；本轮不再启动构建。
