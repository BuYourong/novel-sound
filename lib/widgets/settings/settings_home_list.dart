import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../pages/settings_category_page.dart';
import '../home/home_design.dart';
import 'settings_presentation.dart';
import 'settings_widgets.dart';

/// The phone home and desktop sidebar search the same visible category rows.
class SettingsHomeList extends StatelessWidget {
  const SettingsHomeList({
    super.key,
    required this.categories,
    required this.search,
    required this.onSearchChanged,
    required this.onOpen,
    this.selectedTitle,
  });

  final List<SettingsCategory> categories;
  final TextEditingController search;
  final ValueChanged<String> onSearchChanged;
  final void Function(SettingsCategory category, String? itemTitle) onOpen;
  final String? selectedTitle;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    final query = search.text.trim().toLowerCase();
    final results = <(SettingsCategory, SettingsItem?)>[];
    if (query.isNotEmpty) {
      for (final category in categories) {
        if (category.pageBuilder != null) {
          if (_matches(category.title, category.subtitle, query)) {
            results.add((category, null));
          }
        } else {
          for (final item
              in category.itemsBuilder?.call(context) ?? category.items) {
            if (_matches(item.title, item.subtitle, query)) {
              results.add((category, item));
            }
          }
        }
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: polished
              ? const EdgeInsets.fromLTRB(16, 8, 16, 12)
              : const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: TextField(
            key: const ValueKey('settings-search'),
            controller: search,
            onChanged: onSearchChanged,
            textInputAction: TextInputAction.search,
            style: TextStyle(
              fontSize: 15,
              height: polished ? 1.3 : null,
              color: palette.ink,
            ),
            decoration: polished
                ? _polishedSearchDecoration(palette)
                : _desktopSearchDecoration(palette),
          ),
        ),
        Expanded(
          child: query.isNotEmpty && results.isEmpty
              ? Center(
                  child: Text(
                    '未找到匹配的设置项',
                    style: TextStyle(color: palette.muted),
                  ),
                )
              : polished
              ? _buildGroupedList(context, query, results)
              : _buildDesktopList(context, palette, query, results),
        ),
      ],
    );
  }

  InputDecoration _polishedSearchDecoration(HomePalette palette) {
    final baseBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: palette.line, width: 0.6),
    );
    return InputDecoration(
      hintText: '搜索设置项...',
      hintStyle: TextStyle(fontSize: 15, color: palette.muted),
      isDense: true,
      prefixIcon: Padding(
        padding: const EdgeInsets.only(left: 16, right: 12),
        child: Icon(LucideIcons.search, color: palette.muted, size: 20),
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      suffixIcon: search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '清空搜索',
              icon: Icon(LucideIcons.x, size: 18, color: palette.muted),
              onPressed: () {
                search.clear();
                onSearchChanged('');
              },
            ),
      suffixIconConstraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      filled: true,
      fillColor: palette.surface,
      contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      border: baseBorder,
      enabledBorder: baseBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
          color: palette.eink
              ? Colors.black
              : palette.accentText.withValues(alpha: 0.6),
          width: palette.eink ? 1.2 : 1.0,
        ),
      ),
    );
  }

  InputDecoration _desktopSearchDecoration(HomePalette palette) =>
      InputDecoration(
        hintText: '搜索设置项...',
        hintStyle: TextStyle(color: palette.muted),
        prefixIcon: Icon(Icons.search, color: palette.muted, size: 22),
        suffixIcon: search.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                icon: const Icon(Icons.close, size: 20),
                onPressed: () {
                  search.clear();
                  onSearchChanged('');
                },
              ),
        filled: true,
        fillColor: palette.soft,
        contentPadding: const EdgeInsets.symmetric(vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(28),
          borderSide: BorderSide.none,
        ),
      );

  Widget _buildGroupedList(
    BuildContext context,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) {
    final bottom = MediaQuery.paddingOf(context).bottom + 24;
    if (query.isNotEmpty) {
      return ListView(
        key: const ValueKey('search'),
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
        children: [
          SettingsGroupCard(
            indent: 48,
            children: [
              for (final (category, item) in results)
                SettingsCategoryRow(
                  category: category,
                  title: item?.title,
                  subtitle: item == null
                      ? category.subtitle
                      : '${category.title}${item.subtitle == null ? '' : ' · ${item.subtitle}'}',
                  onTap: () => onOpen(category, item?.title),
                ),
            ],
          ),
        ],
      );
    }
    final groups = <List<SettingsCategory>>[];
    for (final category in categories) {
      if (groups.isEmpty || groups.last.first.group != category.group) {
        groups.add([category]);
      } else {
        groups.last.add(category);
      }
    }
    return ListView(
      key: const ValueKey('categories'),
      padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
      children: [
        for (var i = 0; i < groups.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          SettingsGroupCard(
            indent: 48,
            children: [
              for (final category in groups[i])
                SettingsCategoryRow(
                  key: ValueKey('settings-entry-${category.title}'),
                  category: category,
                  selected: category.title == selectedTitle,
                  onTap: () => onOpen(category, null),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildDesktopList(
    BuildContext context,
    HomePalette palette,
    String query,
    List<(SettingsCategory, SettingsItem?)> results,
  ) => ListView(
    key: ValueKey(query.isEmpty ? 'categories' : 'search'),
    padding: EdgeInsets.fromLTRB(
      16,
      0,
      16,
      MediaQuery.paddingOf(context).bottom + 16,
    ),
    children: [
      Divider(height: 1, thickness: 0, color: palette.line),
      if (query.isEmpty)
        for (final category in categories)
          SettingsCategoryRow(
            key: ValueKey('settings-entry-${category.title}'),
            category: category,
            selected: category.title == selectedTitle,
            onTap: () => onOpen(category, null),
          )
      else
        for (final (category, item) in results)
          SettingsCategoryRow(
            category: category,
            title: item?.title,
            subtitle: item == null
                ? category.subtitle
                : '${category.title}${item.subtitle == null ? '' : ' · ${item.subtitle}'}',
            onTap: () => onOpen(category, item?.title),
          ),
    ],
  );

  static bool _matches(String title, String? subtitle, String query) =>
      title.toLowerCase().contains(query) ||
      (subtitle?.toLowerCase().contains(query) ?? false);
}

class SettingsCategoryRow extends StatelessWidget {
  const SettingsCategoryRow({
    super.key,
    required this.category,
    required this.onTap,
    this.title,
    this.subtitle,
    this.selected = false,
  });

  final SettingsCategory category;
  final VoidCallback onTap;
  final String? title;
  final String? subtitle;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final polished = SettingsPresentation.of(context);
    if (polished) {
      return _buildPolishedRow(palette);
    }
    final color = palette.eink ? palette.ink : _categoryColor(category.title);
    return Material(
      color: selected ? color.withValues(alpha: .07) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.line, width: 0)),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 68),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: palette.dark ? .18 : .09),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(category.icon, size: 21, color: color),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title ?? category.title,
                          style: TextStyle(
                            color: palette.ink,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            subtitle!,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(Icons.chevron_right, size: 22, color: palette.muted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPolishedRow(HomePalette palette) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      splashColor: palette.accentText.withValues(alpha: .08),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: subtitle == null ? 52 : 64),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: subtitle == null ? 14 : 12,
          ),
          child: Row(
            children: [
              Icon(
                settingsPresentationIcon(category.title, category.icon),
                size: 20,
                color: palette.muted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title ?? category.title,
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: palette.muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(
                LucideIcons.chevron_right,
                size: 18,
                color: palette.eink
                    ? palette.ink
                    : palette.muted.withValues(alpha: 0.65),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  static Color _categoryColor(String title) => switch (title) {
    '外观设置' => const Color(0xFF009688),
    '阅读设置' => const Color(0xFFFF5722),
    '听书设置' => const Color(0xFF2979A8),
    '短剧设置' => const Color(0xFFE05279),
    '网络设置' => const Color(0xFF607D8B),
    '功能设置' => const Color(0xFF673AB7),
    '数据管理' => const Color(0xFF795548),
    '同步设置' => const Color(0xFF7B4CB4),
    '核心库' => const Color(0xFFB78616),
    _ => const Color(0xFF3F51B5),
  };
}
