# 阅读菜单与排版移植

规格：joestar817/legado_NG `53a8aa68740d5078a812e29f34019584d61b6b49`。
基线：novel-sound `a7994e27761d6c4d4598d9db3eb6296749cc7618`。
版本冻结 `1.0.207+212`。不新增或修改测试；交付草稿 PR。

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

选择在现有 Flutter 排版／锚点管线上扩展；完整移植 Android 原生阅读器会破坏现有音频、段评、AI 校对和桌面阅读链。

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
