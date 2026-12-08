import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../services/drama_feature_preferences.dart';
import '../home/home_chip.dart';

/// 书架、浏览历史、收藏共用的两层内容筛选。
///
/// 第一层 selected 为 null/book/video/manga/audio/short_story；选中 video 后，
/// [videoType] 控制第二层的真人剧/漫剧/其他。书架、历史、收藏和缓存共用状态。
class ShelfKindFilter extends StatelessWidget {
  const ShelfKindFilter({
    super.key,
    required this.selected,
    required this.onChanged,
    this.videoType,
    this.onVideoTypeChanged,
    this.includeHiddenKinds = false,
    this.showVideoTypes = true,
  });

  final String? selected;
  final ValueChanged<String?> onChanged;
  final String? videoType;
  final ValueChanged<String?>? onVideoTypeChanged;

  /// Downloaded content stays accessible even when online drama is hidden.
  final bool includeHiddenKinds;

  /// 不需要第二层状态的场景可以关闭视频子分类。
  final bool showVideoTypes;

  static const labels = <String?, String>{
    null: '全部',
    'book': '小说',
    'video': '短剧',
    'manga': '漫画',
    'audio': '听书',
    'short_story': '短篇',
  };

  @override
  Widget build(BuildContext context) {
    final showVideoRow =
        showVideoTypes && selected == 'video' && onVideoTypeChanged != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _chipRow(
          context,
          entries: [
            for (final kind in labels.entries)
              if (includeHiddenKinds ||
                  DramaFeaturePreferences.allowsKind(kind.key))
                kind,
          ],
          selectedValue: selected,
          keyPrefix: 'library-shelf-kind',
          onSelected: onChanged,
        ),
        if (showVideoRow) ...[
          const SizedBox(height: 6),
          _chipRow(
            context,
            entries: <MapEntry<String?, String>>[
              const MapEntry(null, '全部'),
              ...VideoTypes.labels.entries,
            ],
            selectedValue: videoType,
            keyPrefix: 'library-video-type',
            onSelected: onVideoTypeChanged!,
          ),
        ],
      ],
    );
  }

  Widget _chipRow(
    BuildContext context, {
    required List<MapEntry<String?, String>> entries,
    required String? selectedValue,
    required String keyPrefix,
    required ValueChanged<String?> onSelected,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 6.0;
      const padding = 9.0;
      final labelWidth = MediaQuery.textScalerOf(context).scale(13) * 2;
      final minimum = (labelWidth + padding * 2).clamp(
        HomeChip.minTapTarget,
        double.infinity,
      );
      final available = constraints.maxWidth;
      final capacity = ((available + gap) / (minimum + gap)).floor().clamp(
        1,
        entries.length,
      );
      final rows = (entries.length / capacity).ceil();
      final columns = (entries.length / rows).ceil();
      final width = ((available - gap * (columns - 1)) / columns)
          .floorToDouble()
          .clamp(0.0, rows == 1 ? minimum + 12 : available);
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final kind in entries)
            SizedBox(
              width: width,
              child: HomeChip(
                key: Key('$keyPrefix-${kind.key ?? 'all'}'),
                label: kind.value,
                horizontalPadding: padding,
                selected: selectedValue == kind.key,
                onTap: () => onSelected(kind.key),
              ),
            ),
        ],
      );
    },
  );
}
