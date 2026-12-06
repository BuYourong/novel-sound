import 'app_log.dart';
import 'desktop_platform.dart';
import 'platform_channel.dart';

/// 系统任务切换器使用的应用名称。
const defaultApplicationLabel = '什锦铺';

const _channel = AppMethodChannel('fqapp/app');

/// 读取当前安装包的 `android:label`，让共存版在最近任务中显示自己的名称。
///
/// 品牌文案仍可固定为“什锦铺”，只有系统标题需要随安装包变化。非 Android
/// 平台、旧核心通道或读取失败时统一回退到 [defaultApplicationLabel]。
Future<String> loadApplicationLabel() async {
  if (!isAndroidPlatform) return defaultApplicationLabel;
  try {
    final label = await _channel.invokeMethod<String>('getApplicationLabel');
    final trimmed = label?.trim() ?? '';
    return trimmed.isEmpty ? defaultApplicationLabel : trimmed;
  } catch (error, stack) {
    AppLog.w(
      'app_identity',
      '读取系统应用名称失败，回退为$defaultApplicationLabel',
      error: error,
      stack: stack,
    );
    return defaultApplicationLabel;
  }
}
