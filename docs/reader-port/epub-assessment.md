# EPUB 原书排版静态评估

评估日期：2026-12-07。项目基线 `a7994e27`，阅读器移植 WIP `3a556178`，分支 `reader-port-wip`。本评估起于该 WIP 的 EPUB 静态评估阶段，收尾时已按续接工作树复核可达性；同轮修改可能使行号继续变化，链接中的符号与文件为定位依据。

**结论：8 个开关已有设置界面与按书保存，但真实原书渲染消费者尚未接入。兑现这些开关需要新增 EPUB 专用 DOM/WebView 排版管线，已达到“涉及渲染管线重写时先停下报工作量、等用户确认”的边界。** 可以把工程限制在 EPUB 正文分支，保留其他来源的 Flutter 阅读器；不能把它描述为只补几个开关参数。

本文只做源码与指定 NG 快照的静态评估。没有实际导入 EPUB，没有运行原书渲染、翻页、位置恢复、AI、朗读或选择操作，也没有执行测试；以下实验能力与缺陷均不构成真实用户路径验证通过的证据。

## 1. 变更摘要与当前可达性

EPUB 静态评估阶段只产出本评估文档。随后续接移除了阅读页无消费者的 `_epubLayout` 字段及读取，没有接通 EPUB 渲染管线；其他 AI／正文改动另见 [实施记录](implementation.md)。当前 EPUB 路径如下：

```text
已在使用：导入 EPUB → 解析为 ChapterContent → 保存章节文本缓存
        → ReaderPage 加载缓存 → AI/替换组合 → Flutter 排版与阅读交互

尚未接通：保留的 source.epub → ReaderEpubDocumentStore 解包资源
        → ReaderEpubSurface → Android ReaderEpubPlugin → reader_epub.js
```

“章节文本缓存”可包含段落、表格、图片等结构化块，并非只剩纯文本；但这一模型没有保留可供原样重放的完整原书 DOM/CSS 排版。

| 位置 | 静态事实与影响 |
| --- | --- |
| [imported_book_store.dart:270–280、293–296](../../lib/services/imported_book_store.dart#L270) | 导入结果保存为 `chapter_00000.txt` 等章节缓存；EPUB 还保留 `source.epub`。原文件保留不等于页面已渲染原书。 |
| [imported_book_store.dart:650–685](../../lib/services/imported_book_store.dart#L650) | 按 spine 读取 HTML/XHTML，解析为 `ChapterContent`，随后 `toCacheText()`；原书 CSS 排版未成为该 Flutter 布局的输入。 |
| [reader_page_content.dart:75–78、144–153](../../lib/pages/reader/reader_page_content.dart#L75) | 正文执行 `_prepareLayout`，随后创建 `ReaderPagedView` 等 Flutter 正文组件。没有 EPUB 原书表面的选择分支。 |
| [reader_page_configuration.dart:318、358](../../lib/pages/reader/reader_page_configuration.dart#L318) | 阅读页向内容设置面板传 `epub: _isEpub`，面板自行读取、保存八开关；刷新复用 `_onReplacementChanged()`，仍只重做内容替换及 Flutter 布局。原来只读无消费者的 `_epubLayout` 字段与读取已移除，没有把配置送入原书表面。 |
| [reader_epub_surface.dart:43、60](../../lib/widgets/reader/reader_epub_surface.dart#L43) | 全树引用检查中，`ReaderEpubController`、`ReaderEpubSurface` 仅有自身定义和内部引用，没有页面创建者。 |
| [reader_epub_document.dart:45–46](../../lib/services/reader_epub_document.dart#L45)、[imported_book_store.dart:362–374](../../lib/services/imported_book_store.dart#L362) | 解包入口存在，但未被阅读页面调用；历史导入若没有原文件，只能继续使用现有文本引擎。 |
| [ReaderEpubPlugin.kt:27–33](../../android/app/src/main/kotlin/com/fqapp/fqapp/ReaderEpubPlugin.kt#L27)、[MainActivity.kt:54–78](../../android/app/src/main/kotlin/com/fqapp/fqapp/MainActivity.kt#L54) | 插件类内部定义了平台视图工厂注册；`MainActivity` 当前没有向引擎添加 `ReaderEpubPlugin`。即使单独创建 Dart 表面，现有引擎也尚未具备这一注册路径。 |

因此，当前用户路径中的 8 个开关全部只有保存与重读，不能报告为已经影响原书排版。

## 2. 八个开关的数据原义与实验消费者

本地配置在 [reader_content_config.dart:129–141](../../lib/services/reader_content_config.dart#L129)：`publisher/font/size/color/decoration/paragraph/title/initial` 全部默认 `true`，使用 `epubLayout.` 加书 URL 的 SHA-256 保存，恢复默认删除本书键。这部分与指定 NG 快照的数据形状相符。

设置界面在 [reader_content_settings_sheet.dart:59–63](../../lib/widgets/reader/reader_content_settings_sheet.dart#L59)。实验表面会将 8 键打包为 `features`，见 [reader_epub_surface.dart:136–147](../../lib/widgets/reader/reader_epub_surface.dart#L136)，但该表面当前不可达。

| 键 | NG 数据原义 | 实验 JS 的静态消费者与局限 |
| --- | --- | --- |
| `publisher` | 原书排版优先，总开关 | [reader_epub.js:76–77](../../android/app/src/main/assets/reader_epub.js#L76)：关闭后令其余 7 类全部进入覆盖分支；代码并未覆盖所有作者 CSS 属性，不能据此认定已完整切换为应用排版。 |
| `font` | 原书字体 | [第 95 行](../../android/app/src/main/assets/reader_epub.js#L95)：覆盖元素 `font-family`、`font-weight`、`font-style`。 |
| `size` | 原书字号 | [第 96 行](../../android/app/src/main/assets/reader_epub.js#L96)：给元素施加正文绝对字号；与保留标题层级、标题开关的组合行为仍需实际验证。 |
| `color` | 原书文字颜色 | [第 97 行](../../android/app/src/main/assets/reader_epub.js#L97)：覆盖文字颜色。 |
| `decoration` | 原书背景与装饰 | [第 98–101 行](../../android/app/src/main/assets/reader_epub.js#L98)：清理背景、背景图、阴影、边框和文字装饰。当前 UI“文字装饰”窄于 NG 原义。 |
| `paragraph` | 原书段落格式 | [第 102–106 行](../../android/app/src/main/assets/reader_epub.js#L102)：覆盖部分块元素的间距、行高、字距、对齐、缩进和 padding；不等于覆盖全部段落排版 CSS。 |
| `title` | 标题特殊样式 | [第 109–116 行](../../android/app/src/main/assets/reader_epub.js#L109)：只识别 `h1`–`h6`，不能覆盖所有用 class、div、span 表达的书内标题。 |
| `initial` | 首字特殊样式 | [第 118–122 行](../../android/app/src/main/assets/reader_epub.js#L118)：通用 `::first-letter` 覆盖与类名启发式。当前 UI“首字下沉”窄于 NG 原义。 |

此表说明的是代码意图。当前实际阅读路径没有调用这些 JS 消费者，任何一项都不能计为已生效。

### 指定 NG 快照证据

本地快照根目录：`C:\Users\ch6vip\AppData\Local\Temp\reader-gap-audit-20261207\app\src\main\java\io\legado\app`。下列路径均相对于该根目录，行号来自本次读取，未用外部网页替代证据：

| 快照文件与行号 | 支持的判断 |
| --- | --- |
| `help\config\EpubLayoutPreferences.kt:13–35` | 8 键名称、原义、默认值、书级 SHA-256 键和恢复默认行为。 |
| `ui\book\read\config\EpubLayoutSheet.kt:71–86` | 总开关与 7 个原书样式开关；设置改变调用样式刷新。 |
| `ui\book\read\epub\EpubLayoutController.kt:1060–1103、1131–1137` | 原生阅读样式、原书 `features`、`readerDefaults` 和 `readerStyle` 被送入 EPUB 排版链，而非只保存设置。 |
| `ui\book\read\epub\EpubPreparedContent.kt:138–147` | NG 组合缓存源位置与已处理内容映射，再建立 `EpubContentProjection`，绑定原生正文段落和行。 |
| `ui\book\read\epub\EpubProjectionJson.kt:8–36` | DOM 节点、文本与原文字符范围以 runs 传送，包含排除元素与媒体位置。 |

指定快照中没有检索到 JS/HTML 资产，故未逐条核验 NG 脚本内部的 CSS 覆盖算法，也不声称实验 JS 已与 NG 运行时等价。

## 3. 清理项与必须统一的契约

续接已移除阅读页无消费者的 `_epubLayout` 字段与读取；书级存储、设置面板及不可达原型仍保留为 WIP。获准实施后，下列契约必须先明确单一所有者，不能保留两条解析路径靠列表下标猜测映射。

### 章节、目录与资源

现有导入器按 spine 构造应用章节；实验解包器又独立扫描 spine，并按索引套用原有章节标题，见 [reader_epub_document.dart:116–123、188–243](../../lib/services/reader_epub_document.dart#L116)。两者对编码和 manifest media-type 的处理不同：现有导入器调用 `_decodeXmlBytes` 并筛选 HTML/XHTML，实验路径使用 UTF-8 容错解码且未使用相同 media-type 筛选。不能假设所有 EPUB 都会产生完全相同的章节列表。

`ReaderEpubSection` 仅有 `path/title`，见 [reader_epub_document.dart:13–17](../../lib/services/reader_epub_document.dart#L13)。现有章节目录与完整 EPUB 的 nav/NCX 层级、片段及同文件多个目录项不是一个契约。最小方案可先承诺现有章节目录，但完整 EPUB 原目录须另行确认范围。

### 源偏移与显示偏移

实验 JS 在 [reader_epub.js:8–17](../../android/app/src/main/assets/reader_epub.js#L8) 直接拼接 DOM TextNode；现有 `ChapterContent` 会组织段落、换行并归一化文本，见 [chapter_text_formatter.dart:442–476、613–625](../../lib/services/chapter_text_formatter.dart#L442)。两者即使都用 UTF-16 长度，仍不是同一坐标系。

现有阅读历史以 `positionVersion: 2` 保存映射后的源偏移，见 [reader_page_progress.dart:405–410](../../lib/pages/reader/reader_page_progress.dart#L405)。不能直接把 DOM 偏移写入该字段。字体切换、隐藏标题、图片加载、旋转、AI 改文、简繁转换和重新分段都要求稳定映射。NG 的专用 projection 与字符 runs 说明这是一块实质工程。

### 实验分页验证边界

[reader_epub.js:148–152](../../android/app/src/main/assets/reader_epub.js#L148) 的下一页边界条件使用：

```javascript
scrollX + viewportWidth >= (pages - 1) * viewportWidth + .5
```

例如 3 页章节在第二页时左侧为 `2 * viewportWidth`，右侧为 `2 * viewportWidth + .5`，此刻尚不会跨章。不能删去 `.5` 后推导“必定跳过末页”。本轮没有运行这一行为，没有确认分页缺陷；后续仍需核对页数、最后一页、实际滚动位置与跨章边界的真实输入输出。

## 4. 真实路径验证记录与风险

**本轮没有实际 EPUB 验证记录。** 仅确认实验组件静态上具备资源解包、Android 本地资源代理、JS 注入、基础多栏/滚动、点击翻页、选择事件和图片点击事件。未证明其在真实书籍上可正常工作。

| 用户路径 | 当前依赖与新增管线风险 | 源码证据 |
| --- | --- | --- |
| 进度、书签、恢复位置 | Flutter source/display 映射与 DOM 文本位置不同；重排时必须双向恢复，不能共用未经转换的整数。 | [reader_page_progress.dart:405–410](../../lib/pages/reader/reader_page_progress.dart#L405)、[reader_epub.js:8–17、35–73](../../android/app/src/main/assets/reader_epub.js#L8) |
| 目录、内部链接 | 实验表面支持按 section 换文档，缺少完整目录层级/fragment 模型；两个解析器还可能产生不同索引。 | [reader_epub_document.dart:13–17、116–123](../../lib/services/reader_epub_document.dart#L13)、[ReaderEpubPlugin.kt:99–109](../../android/app/src/main/kotlin/com/fqapp/fqapp/ReaderEpubPlugin.kt#L99) |
| AI、替换、简繁与分段 | 当前正文先由 `AiReadingController` 等生成组合结果；原型渲染的是解包 XHTML，没有把处理结果投影回 DOM。直接接入会导致设置或校对结果与显示正文分离。 | [reader_page_chapter_loading.dart:21–57](../../lib/pages/reader/reader_page_chapter_loading.dart#L21)、[reader_epub_document.dart:232–243](../../lib/services/reader_epub_document.dart#L232) |
| 系统朗读、从本段听、句子跟随 | TTS 以组合后的块文本、段落 ID 和累计偏移启动；高亮和跟随依赖 `ReaderChapterLayout`。实验通道没有对应 DOM 范围绘制和现有音频坐标桥接。 | [reader_page_listening_launch.dart:98–141](../../lib/pages/reader/reader_page_listening_launch.dart#L98)、[reader_page_listening.dart:80–83、279–292](../../lib/pages/reader/reader_page_listening.dart#L80) |
| 长按、选择、划线、搜索落点 | 当前 Flutter 生成选择几何并保存源偏移；JS 只报告选中文本范围，未接应用工具栏、划线持久化及跨页选择。 | [reader_page_selection_overlay.dart:8–57](../../lib/pages/reader/reader_page_selection_overlay.dart#L8)、[reader_page_selection.dart:673–687](../../lib/pages/reader/reader_page_selection.dart#L673)、[reader_epub.js:164–168](../../android/app/src/main/assets/reader_epub.js#L164) |
| 自动翻页、动画、墨水屏 | 既有分页/自动阅读接口无法直接驱动 WebView；实验只有基础滚动与边界事件，需确定受支持行为和输入优先级。 | [reader_page_content.dart:144–174](../../lib/pages/reader/reader_page_content.dart#L144)、[reader_epub.js:148–156](../../android/app/src/main/assets/reader_epub.js#L148) |
| 跨平台 | 当前实验仅 Android；其他平台直接显示说明文字。Windows 已有 `webview_windows` 依赖，但没有 EPUB 消费者；依赖存在不构成适配。 | [reader_epub_surface.dart:253–255](../../lib/widgets/reader/reader_epub_surface.dart#L253)、[pubspec.yaml:71–72](../../pubspec.yaml#L71) |

## 5. 最小可靠实施范围与工期估算

建议最小可靠范围是：Android、本地无 DRM 的可重排 EPUB、原书 CSS/图片/内嵌字体、8 个开关、现有章节目录、翻页/滚动、位置恢复、应用内选择与划线；当前已提供的 AI/替换/朗读用户路径须明确保留并完成映射，不能默默降级。

固定版式、RTL/竖排、完整 nav/NCX 原目录与其他平台应分别确认。上述最小范围不能被表述为完整 NG EPUB 阅读器移植，也不承诺所有 EPUB 格式特性。

以下为一名熟悉本项目的工程师、可持续使用真实 Android 设备的粗估人日，包含真实用户路径验收，不包含编写或维护测试。是范围评估，不是交付日期承诺。

| 工作项 | 人日范围 |
| --- | ---: |
| 章节、文档、目录与源锚点契约统一 | 2–4 |
| 资源与编码处理、8 开关真实 CSS 消费及样式重排 | 3–5 |
| 页面接入、生命周期、分页边界、历史与书签恢复 | 3–5 |
| AI/替换/简繁投影、朗读跟随、应用选择与划线适配 | 6–10 |
| 真实 EPUB 样本与真机用户路径验收、修复 | 3–5 |
| **Android 保留现有主要用户路径合计** | **17–29** |
| 其他平台适配与各平台真实路径验证 | **额外 12–25** |

若用户明确批准缩减为“Android 原书显示、8 开关、基本翻页与恢复”，并显式暂缓 AI/替换、朗读跟随和完整应用选择交互，可收窄为约 **8–14 人日**。该方案是功能范围缩减，不能作为现有阅读器的等价替换交付，也不能由实施者默认选用。

## 6. 遗留风险与需用户确认的边界

当前应停在评估与整理材料阶段，不继续接线或重写渲染器。开始后续实现之前，需要用户确认：

1. 是否接受新增 EPUB 专用渲染管线，以及 Android 先行的范围。
2. 采用保留现有主要用户路径的 **17–29 人日**方案，还是明确批准功能缩减的 **8–14 人日**方案。
3. 是否将完整原目录、固定版式、RTL/竖排和跨平台支持纳入本轮；若纳入，需重新估算对应范围。

客观未验证项包括真实 EPUB 的 CSS/字体加载、页面末尾与跨章、图片异步重排、旋转恢复、原有阅读位置迁移、AI/替换显示一致性、朗读跟随、选择与划线，以及非 Android 平台。没有用构建、静态检查或测试结果替代这些用户路径验证。
