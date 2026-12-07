# #612 手机设置呈现修整验收

## 变更摘要

在 #612 已定的十类、31 项清单上，只修手机设置首页、直接分类页及其选择器的呈现。版本保持 **1.0.207+212**；PR 保持草稿，不合并。本轮开始前已阅读 [审计清单](AUDIT.md)、原 [#612 归属报告与截图](../settings-page/README.md)，并补齐同配置的改前原图。

审计源码基线 `76c0f8c1503e85173b9a255280a7819ee47f1a84`。改前 APK 来自 `89f77dc77e737240fef81a6211f88d784dc13b3b`；两提交之间 `lib` 与 `pubspec.yaml` 无差异。改后 APK 由本轮最终 Dart 工作树构建，未混入其他分支。

| 审计项 | 可见违规及修整 | 代表性同屏对照 |
| --- | --- | --- |
| A1 | 首页多色图标块改为 `HomePalette.accentText` 的同一强调色；搜索、分类和箭头统一 Lucide。浅色、深色、OLED 从当前主题解析；墨水屏解析为黑白。手机路径没有新增固定 hex。 | [经典首页](compare/classic-light/home.png)、[档案首页](compare/archive-dark/home.png) |
| A2 | 档案分类去掉外框、页头装饰线、背景网格、`SYSTEM / …` 编号；普通分类只保留行间发丝分隔。核心库保留原单层分组，关于支持区为单层中性块。 | [档案外观](compare/archive-light/appearance.png)、[档案阅读](compare/archive-dark/reading.png) |
| A3 | 直接分类的行图标、箭头、下拉与选中标记统一 Lucide，行内统一中心线；无必须保留的非 Lucide 例外。Logo、赞赏码是原图片资产。 | [听书](compare/archive-light/listening.png)、[核心库](compare/classic-light/core.png) |
| A4 | 「主题风格」删除「经典主题、档案主题」概述，保留当前风格值。搜索仍使用原副标题元数据。 | [外观](compare/classic-light/appearance.png) |
| A5 | 关于支持区使用中性底、同主题强调色按钮，去 logo 彩色阴影、重复介绍和档案编号；保留完整本地签名解密说明、版本与全部操作。 | [浅色关于](compare/archive-light/about.png)、[深色关于](compare/classic-dark/about.png) |
| A6 | 对照实际截图修正本轮可见的 14/10/7/6/5/2dp 间距或圆角：手机列表左右16、顶部12；图标间距12/16、小圆角8、搜索内边距12；返回触控区域48；选择器长值有宽度约束。字体大小、行高系数、发丝线宽不当作间距批量改写。 | [外观密度](compare/archive-light/appearance.png)、[关于间距](compare/classic-light/about.png) |

涉及文件：`settings_page.dart`、`settings_category_page.dart`、`about_page.dart`、`core_library_page.dart`，以及设置首页、共享行、档案开关、选择器和菜单的六个组件文件。新增 `SettingsPresentation` 标记仅选择手机设置首页和直接分类；共享组件的原默认呈现仍保留给其他页面及 Windows。

31 项归属逐项沿用 [原完整对账表](../settings-page/README.md#新旧归属逐项对账)：外观6、阅读5、听书5、短剧2、网络2、功能4、数据4、同步1、核心库1、关于1，**31 → 31，丢失0、新增设置功能0**。本轮 `settings_page.dart` 差异只有 import 和手机壳包装，分类清单、条件、偏好键、保存与路由回调未变。

以下每个链接均为原始 MuMu 截图左右拼接，左改前、右改后；未改动屏幕内容。每侧原图分别保存在 `before/`、`after/` 的同名路径。四组完整11屏，加四组 OLED/墨水屏各2屏，共 **52 张改前 + 52 张改后 + 52 张同屏对照**。

| 页面 | 经典浅色 | 经典深色 | 档案浅色 | 档案深色 |
| --- | --- | --- | --- | --- |
| 首页 | [改前／改后](compare/classic-light/home.png) | [改前／改后](compare/classic-dark/home.png) | [改前／改后](compare/archive-light/home.png) | [改前／改后](compare/archive-dark/home.png) |
| 外观 | [改前／改后](compare/classic-light/appearance.png) | [改前／改后](compare/classic-dark/appearance.png) | [改前／改后](compare/archive-light/appearance.png) | [改前／改后](compare/archive-dark/appearance.png) |
| 阅读 | [改前／改后](compare/classic-light/reading.png) | [改前／改后](compare/classic-dark/reading.png) | [改前／改后](compare/archive-light/reading.png) | [改前／改后](compare/archive-dark/reading.png) |
| 听书 | [改前／改后](compare/classic-light/listening.png) | [改前／改后](compare/classic-dark/listening.png) | [改前／改后](compare/archive-light/listening.png) | [改前／改后](compare/archive-dark/listening.png) |
| 短剧 | [改前／改后](compare/classic-light/drama.png) | [改前／改后](compare/classic-dark/drama.png) | [改前／改后](compare/archive-light/drama.png) | [改前／改后](compare/archive-dark/drama.png) |
| 网络 | [改前／改后](compare/classic-light/network.png) | [改前／改后](compare/classic-dark/network.png) | [改前／改后](compare/archive-light/network.png) | [改前／改后](compare/archive-dark/network.png) |
| 功能 | [改前／改后](compare/classic-light/features.png) | [改前／改后](compare/classic-dark/features.png) | [改前／改后](compare/archive-light/features.png) | [改前／改后](compare/archive-dark/features.png) |
| 数据 | [改前／改后](compare/classic-light/data.png) | [改前／改后](compare/classic-dark/data.png) | [改前／改后](compare/archive-light/data.png) | [改前／改后](compare/archive-dark/data.png) |
| 同步 | [改前／改后](compare/classic-light/sync.png) | [改前／改后](compare/classic-dark/sync.png) | [改前／改后](compare/archive-light/sync.png) | [改前／改后](compare/archive-dark/sync.png) |
| 核心库 | [改前／改后](compare/classic-light/core.png) | [改前／改后](compare/classic-dark/core.png) | [改前／改后](compare/archive-light/core.png) | [改前／改后](compare/archive-dark/core.png) |
| 关于 | [改前／改后](compare/classic-light/about.png) | [改前／改后](compare/classic-dark/about.png) | [改前／改后](compare/archive-light/about.png) | [改前／改后](compare/archive-dark/about.png) |

| 抽查 | 首页 | 外观分类 |
| --- | --- | --- |
| 经典 OLED | [对照](compare/classic-oled/home.png) | [对照](compare/classic-oled/appearance.png) |
| 档案 OLED | [对照](compare/archive-oled/home.png) | [对照](compare/archive-oled/appearance.png) |
| 经典墨水屏 | [对照](compare/classic-eink/home.png) | [对照](compare/classic-eink/appearance.png) |
| 档案墨水屏 | [对照](compare/archive-eink/home.png) | [对照](compare/archive-eink/appearance.png) |

## 清理项

移除手机路径中的分类多色分支、档案分类外框及装饰编号、关于独立紫色与重复介绍，移除本轮可见的非网格间距。Windows 的原配色、双栏与原组件默认值保留；直接分类之外的子页不继承本轮标记。没有删除设置入口或修改测试、版本、依赖与锁文件。

模拟器收尾记录待本轮最后路径完成后填写。

## 真实路径验证记录

2026-12-07，MuMu Android 12 实例 `QA-PR503`（`127.0.0.1:16384`），正常显示900×1600、240dpi。经典浅色使用跟随系统（系统浅色），档案浅色显式浅色；深色矩阵 OLED 关闭，OLED 抽查开启；墨水屏独立选择。每套完整矩阵均从「我的→应用设置」进入，逐一打开十类。

- Android 短剧开启时，浅色可见入口 **27**，深色为 **28**（多 OLED）；截图核对外观5/6、阅读5、听书5、短剧2、网络1、功能2、数据4、同步1、核心库1、关于1。代理与两项桌面快捷键仍不出现在 Android。全部功能副标题、状态及当前值保留。
- 两套首页均为搜索＋十类平铺行；同一屏只有主题强调色与中性色。四套关于均无裁切、独立紫色块或重复概述。档案去外壳后，开关、当前值与说明仍对齐。OLED 画布为纯黑；墨水屏黑白且切换动画禁用、OLED 隐藏。
- 路径截图索引与最终清理结果待补。

辅助检查：聚焦本轮10个 Dart 文件的 `flutter analyze --no-pub` 无问题；release APK 构建完成。未新增、修改或运行测试。上述检查不替代本报告的真实点击和渲染证据。

本地验收 APK：`build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`，24.6MB，SHA-256 `2899a919218657f8981f1b731184224168d0c91b30753be25ceeef6d1ebf96ef`。使用项目既有 `FQAPP_COEXIST=true` 和本地 Android Debug 证书；包名 `com.fqapp.fqapp.mod`，versionName `1.0.207`、versionCode `2212`（共存构建原有+2000偏移）。关于实际显示 **1.0.207 (212)**。未发布正式安装包。

## 遗留风险与阻塞

- Windows 两栏不纳入本轮；仅通过差异隔离核对未改其路径。未在 iOS、Linux 或物理 Android 设备验收。
- MuMu 没有 TTS 引擎，验证到原系统朗读页空状态，不代表实际语音输出已验证。
- 未执行清空历史、备份恢复、核心替换、远程同步写入或付款；这些处理函数与目标地址保留，子页内部未修整。
- 极端字体、横屏、刘海和全部屏幕尺寸未穷举；本报告以列明配置的 MuMu 实际渲染为边界。
