import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../pages/ai_reading/settings/ai_settings_page.dart';
import '../../services/ai_reading/ai_client.dart';
import '../../services/ai_reading/ai_request_foreground.dart';
import '../../services/ai_reading/ai_settings.dart';
import '../../services/native_player.dart';
import '../../services/reader_ai_features.dart';
import '../ai_reading/ai_ui.dart';

Future<void> showReaderAiFeaturesSheet(
  BuildContext context, {
  required String bookId,
  required String bookName,
  required String bookAuthor,
  required String chapterId,
  required String chapterTitle,
  required String chapterText,
  required VoidCallback onPurify,
  required VoidCallback onChanged,
  int paragraphIndex = 0,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => _ReaderAiFeaturesSheet(
    bookId: bookId,
    bookName: bookName,
    bookAuthor: bookAuthor,
    chapterId: chapterId,
    chapterTitle: chapterTitle,
    chapterText: chapterText,
    paragraphIndex: paragraphIndex,
    onPurify: onPurify,
    onChanged: onChanged,
  ),
);

enum _Page { home, scene, gallery, route }

class _ReaderAiFeaturesSheet extends StatefulWidget {
  const _ReaderAiFeaturesSheet({
    required this.bookId,
    required this.bookName,
    required this.bookAuthor,
    required this.chapterId,
    required this.chapterTitle,
    required this.chapterText,
    required this.paragraphIndex,
    required this.onPurify,
    required this.onChanged,
  });
  final String bookId;
  final String bookName;
  final String bookAuthor;
  final String chapterId;
  final String chapterTitle;
  final String chapterText;
  final int paragraphIndex;
  final VoidCallback onPurify;
  final VoidCallback onChanged;
  @override
  State<_ReaderAiFeaturesSheet> createState() => _ReaderAiFeaturesSheetState();
}

class _ReaderAiFeaturesSheetState extends State<_ReaderAiFeaturesSheet> {
  final _store = ReaderAiFeaturesStore.instance;
  final _settings = AiSettingsStore.instance;
  _Page _page = _Page.home;
  ReaderAiFeature _feature = ReaderAiFeature.purify;
  bool _loaded = false;
  bool _busy = false;
  String? _error;
  String? _message;
  String _source = '';
  NativePlayer? _player;
  String? _audioPath;
  bool _playing = false;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<Object>? _playerErrors;

  @override
  void initState() {
    super.initState();
    _source = widget.chapterText;
    _load();
  }

  Future<void> _load() async {
    try {
      await _store.load();
      _audioPath = _store.savedSpeechPath(
        bookId: widget.bookId,
        chapterId: widget.chapterId,
        text: _source,
      );
      if (mounted) {
        setState(() {
          _loaded = true;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'AI 配置加载失败：$error');
    }
  }

  @override
  void dispose() {
    _playingSubscription?.cancel();
    _playerErrors?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _openSettings() async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => const AiSettingsPage()));
    if (mounted) setState(() {});
  }

  Future<void> _saveRoute(ReaderAiFeatureRoute value) async {
    try {
      await _store.saveRoute(_feature, value);
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) setState(() => _error = '功能配置保存失败：$error');
    }
  }

  Future<void> _saveScene(ReaderAiScenePreferences value) async {
    try {
      await _store.saveScenePreferences(widget.bookId, value);
      widget.onChanged();
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) setState(() => _error = '本书插图设置保存失败：$error');
    }
  }

  Future<bool> _consent(ReaderAiFeature feature) async {
    if (_settings.device.deviceDisabled) {
      setState(() => _error = '本机已停用 AI 请求，请在 AI 设置中恢复后再试');
      return false;
    }
    final selected = _store.route(feature);
    final provider = _settings.provider(selected.providerId);
    if (provider == null || selected.modelId.trim().isEmpty) {
      setState(() {
        _page = _Page.route;
        _feature = feature;
        _error = '请选择支持${feature.label}的提供商和模型';
      });
      return false;
    }
    if (_settings.device.cloudConsent) return true;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('允许发送正文给 AI？'),
        content: Text(
          '本次${feature.label}会把所选正文及已开启的匹配人物头像发送至 ${provider.host}，使用模型 ${selected.modelId}。内容会离开本机；服务商可能收费。每次生成均由你手动触发，可在 AI 设置中撤回授权及设置预算。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('同意并继续'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return false;
    await _settings.saveDevice(_settings.device.copyWith(cloudConsent: true));
    return true;
  }

  Future<void> _run(ReaderAiFeature feature) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    var confirmed = false;
    try {
      if (!await _consent(feature) || !mounted) return;
      await AiRequestForeground.ensureNotificationPermission();
      if (!mounted) return;
      while (true) {
        try {
          switch (feature) {
            case ReaderAiFeature.purify:
              await _store.preparePurify(widget.bookId);
              if (!mounted) return;
              Navigator.of(context).pop();
              widget.onPurify();
              return;
            case ReaderAiFeature.characters:
              final count = await _store.extractCharacters(
                bookId: widget.bookId,
                bookName: widget.bookName,
                bookAuthor: widget.bookAuthor,
                chapterId: widget.chapterId,
                chapterTitle: widget.chapterTitle,
                text: _source,
                confirmedOverBudget: confirmed,
              );
              widget.onChanged();
              if (mounted) {
                setState(() => _message = '已导入 $count 位人物，可在人物面板查看与编辑');
              }
            case ReaderAiFeature.scene:
              await _store.generateScene(
                bookId: widget.bookId,
                bookName: widget.bookName,
                bookAuthor: widget.bookAuthor,
                chapterId: widget.chapterId,
                chapterTitle: widget.chapterTitle,
                paragraphIndex: widget.paragraphIndex,
                text: _source,
                confirmedOverBudget: confirmed,
              );
              widget.onChanged();
              if (mounted) {
                setState(() {
                  _page = _Page.gallery;
                  _message = '插图已保存到本书图库';
                });
              }
            case ReaderAiFeature.readAloud:
              final path = await _store.synthesizeSpeech(
                bookId: widget.bookId,
                chapterId: widget.chapterId,
                text: _source,
                confirmedOverBudget: confirmed,
              );
              _audioPath = path;
              if (mounted) await _playSavedAudio();
              if (mounted) setState(() => _message = '语音已保存，可在本面板重复播放而无需重新生成');
          }
          break;
        } on AiNetworkException catch (error) {
          if (error.code == 'BUDGET_CONFIRM' && !confirmed && mounted) {
            if (!await showAiBudgetDialog(context, error.message) || !mounted) {
              return;
            }
            confirmed = true;
            continue;
          }
          rethrow;
        }
      }
    } on AiNetworkException catch (error) {
      if (mounted) setState(() => _error = '${error.message}（${error.code}）');
    } catch (error) {
      if (mounted) setState(() => _error = '操作未完成：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _playSavedAudio() async {
    final path = _audioPath;
    if (path == null) return;
    await _playingSubscription?.cancel();
    await _playerErrors?.cancel();
    await _player?.dispose();
    if (!mounted) return;
    final player = NativePlayer(audioOnly: true);
    _player = player;
    _playingSubscription = player.playingStream.listen((value) {
      if (mounted) setState(() => _playing = value);
    });
    _playerErrors = player.errorStream.listen((error) {
      if (mounted) setState(() => _error = '音频播放失败：$error');
    });
    await NativePlayer.pauseOthers(player);
    await player.create(File(path).uri.toString(), '');
    if (!mounted) {
      await player.dispose();
      return;
    }
    await player.play();
  }

  Future<void> _editSource() async {
    final value = await showAiTextInputDialog(
      context,
      title: '本次使用的正文',
      hint: '人物提取、场景插图及 AI 朗读使用此文本',
      initial: _source,
      maxLines: 10,
    );
    if (value != null && mounted) setState(() => _source = value);
  }

  Future<void> _generateScene() async {
    if (_busy) return;
    if (!_store.scenePreferences(widget.bookId).simple) {
      setState(() => _busy = true);
      final value = await showAiTextInputDialog(
        context,
        title: '准备场景插图',
        hint: '确认要绘制的正文片段；生成后插入该段下方',
        initial: _source,
        maxLines: 8,
      );
      if (mounted) setState(() => _busy = false);
      if (value == null || !mounted) return;
      setState(() => _source = value);
    }
    await _run(ReaderAiFeature.scene);
  }

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(title, style: Theme.of(context).textTheme.titleSmall),
  );

  Widget _link(
    String title,
    String subtitle,
    VoidCallback onTap, {
    IconData icon = Icons.chevron_right,
  }) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: subtitle.isEmpty ? null : Text(subtitle),
    trailing: Icon(icon),
    onTap: _busy ? null : onTap,
  );

  List<Widget> _home() => [
    _heading('当前书籍'),
    _link(
      '本书场景插图设置',
      widget.bookName,
      () => setState(() => _page = _Page.scene),
    ),
    _link(
      '本书插图库',
      '已保存 ${_store.scenesFor(widget.bookId).length} 张',
      () => setState(() => _page = _Page.gallery),
    ),
    _heading('本次操作'),
    _link(
      '使用的正文',
      '${widget.chapterTitle} · ${_source.length} 字，点击检查或修改',
      _editSource,
      icon: Icons.edit_outlined,
    ),
    Text(
      '仅点击下方操作才会请求提供商。人物提取会合并到本书人物库，图像和音频保存于本机。',
      style: Theme.of(context).textTheme.bodySmall,
    ),
    const SizedBox(height: 10),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(ReaderAiFeature.purify),
          icon: const Icon(Icons.auto_fix_high),
          label: const Text('本章净化'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(ReaderAiFeature.characters),
          icon: const Icon(Icons.people_outline),
          label: const Text('提取人物卡'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _generateScene,
          icon: const Icon(Icons.image_outlined),
          label: const Text('生成场景插图'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(ReaderAiFeature.readAloud),
          icon: const Icon(Icons.record_voice_over_outlined),
          label: const Text('生成 AI 朗读'),
        ),
      ],
    ),
    if (_audioPath != null) _audioControls(),
    _heading('全局功能配置'),
    for (final feature in ReaderAiFeature.values)
      _link(
        feature.label,
        _routeDescription(feature),
        () => setState(() {
          _feature = feature;
          _page = _Page.route;
        }),
      ),
    _link(
      '提供商、授权与预算',
      '复用现有 AI 提供商与安全凭据',
      _openSettings,
      icon: Icons.settings_outlined,
    ),
  ];

  String _routeDescription(ReaderAiFeature feature) {
    final selected = _store.route(feature);
    final provider = _settings.provider(selected.providerId);
    return provider == null || selected.modelId.isEmpty
        ? '尚未配置'
        : '${provider.label} · ${selected.modelId}';
  }

  Widget _audioControls() => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            _playing ? '正在播放已保存的 AI 语音' : 'AI 语音已保存',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        TextButton.icon(
          onPressed: () async {
            try {
              if (_playing) {
                await _player?.pause();
              } else {
                await _playSavedAudio();
              }
            } catch (error) {
              if (mounted) setState(() => _error = '音频播放失败：$error');
            }
          },
          icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
          label: Text(_playing ? '暂停' : '播放'),
        ),
      ],
    ),
  );

  List<Widget> _sceneSettings() {
    final value = _store.scenePreferences(widget.bookId);
    return [
      _heading('《${widget.bookName}》'),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('使用人物头像参考'),
        subtitle: const Text('匹配本段人物头像；提供商需支持图像编辑接口'),
        value: value.avatarReference,
        onChanged: _busy
            ? null
            : (enabled) => _saveScene(value.copyWith(avatarReference: enabled)),
      ),
      DropdownButtonFormField<String>(
        initialValue: sceneStyles.containsKey(value.styleId)
            ? value.styleId
            : '',
        decoration: const InputDecoration(labelText: '默认画风'),
        items: [
          const DropdownMenuItem(value: '', child: Text('未指定')),
          for (final entry in sceneStyles.entries)
            DropdownMenuItem(value: entry.key, child: Text(entry.value.label)),
        ],
        onChanged: _busy
            ? null
            : (style) => _saveScene(
                value.copyWith(styleId: style ?? '', lastStandardStyleId: ''),
              ),
      ),
      const SizedBox(height: 12),
      _link(
        '默认图片尺寸 / 比例',
        value.imageSizeKey?.isNotEmpty == true
            ? value.imageSizeKey!
            : '跟随提供商默认',
        () async {
          final size = await showAiTextInputDialog(
            context,
            title: '图像尺寸',
            hint: '例如 1024x1024、1536x1024、1024x1536；留空跟随提供商',
            initial: value.imageSizeKey ?? '',
            maxLines: 1,
          );
          if (size != null) {
            await _saveScene(value.copyWith(imageSizeKey: size));
          }
        },
        icon: Icons.aspect_ratio,
      ),
      Text(
        '尺寸须由所选模型支持。横向 1536x1024、方形 1024x1024、竖向 1024x1536 可直接填写。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('简化生成流程'),
        subtitle: const Text('手动生成时直接使用已选择的正文，跳过片段编辑'),
        value: value.simple,
        onChanged: _busy
            ? null
            : (enabled) => _saveScene(value.copyWith(simple: enabled)),
      ),
      _heading('正文图片高度上限 · ${value.heightLimitPercent}%'),
      Slider(
        value: value.heightLimitPercent.toDouble(),
        min: 30,
        max: 85,
        divisions: 11,
        label: '${value.heightLimitPercent}%',
        onChanged: _busy
            ? null
            : (height) =>
                  _saveScene(value.copyWith(heightPercent: height.round())),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('在正文显示已保存插图'),
        value: !value.hideSavedInText,
        onChanged: _busy
            ? null
            : (enabled) =>
                  _saveScene(value.copyWith(hideSavedInText: !enabled)),
      ),
      _link('本书插图库', '预览与删除已保存插图', () => setState(() => _page = _Page.gallery)),
      FilledButton.icon(
        onPressed: _busy ? null : _generateScene,
        icon: const Icon(Icons.image_outlined),
        label: const Text('手动生成场景插图'),
      ),
    ];
  }

  List<Widget> _gallery() {
    final images = _store.scenesFor(widget.bookId);
    final preferences = _store.scenePreferences(widget.bookId);
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('在正文显示已保存插图'),
        value: !preferences.hideSavedInText,
        onChanged: _busy
            ? null
            : (enabled) =>
                  _saveScene(preferences.copyWith(hideSavedInText: !enabled)),
      ),
      if (images.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 30),
          child: Text('本书还没有保存的场景插图'),
        ),
      for (final image in images)
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => _preview(image),
                child: Image.file(
                  File(image.path),
                  height: 180,
                  fit: BoxFit.contain,
                  errorBuilder: (_, error, stack) => const SizedBox(
                    height: 100,
                    child: Center(child: Text('图片文件不可用')),
                  ),
                ),
              ),
              ListTile(
                title: Text(image.chapterTitle),
                subtitle: Text(
                  '第 ${image.paragraphIndex + 1} 段后 · ${image.createdAt.toLocal().toString().substring(0, 16)}',
                ),
                onTap: () => _preview(image),
                trailing: IconButton(
                  tooltip: '删除插图',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _removeScene(image),
                ),
              ),
            ],
          ),
        ),
    ];
  }

  Future<void> _preview(ReaderAiSceneImage image) => showDialog<void>(
    context: context,
    builder: (context) => Dialog.fullscreen(
      child: SafeArea(
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(image.chapterTitle),
                  ),
                ),
                IconButton(
                  tooltip: '关闭预览',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Expanded(
              child: InteractiveViewer(
                minScale: .5,
                maxScale: 5,
                child: Center(
                  child: Image.file(
                    File(image.path),
                    errorBuilder: (_, error, stack) => const Text('图片文件不可用'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _removeScene(ReaderAiSceneImage image) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这张场景插图？'),
        content: Text('将从本书图库与正文移除《${image.chapterTitle}》的这张插图。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _store.removeScene(image);
      widget.onChanged();
      if (mounted) setState(() {});
    } catch (error) {
      if (mounted) setState(() => _error = '删除失败：$error');
    }
  }

  List<Widget> _routeSettings() {
    final selected = _store.route(_feature);
    final providers = _settings.providers;
    final provider = _settings.provider(selected.providerId);
    return [
      _heading('全局 · ${_feature.label}'),
      Text(switch (_feature) {
        ReaderAiFeature.purify => '使用现有正文校对链路；可为净化单独选择聊天模型。',
        ReaderAiFeature.characters => '使用 chat/completions 提取人物，再合并到本书人物库。',
        ReaderAiFeature.scene =>
          '使用 images/generations；启用头像参考且存在匹配头像时使用 images/edits。需要图像模型。',
        ReaderAiFeature.readAloud => '使用 audio/speech 生成 MP3。需要支持语音合成的模型。',
      }),
      const SizedBox(height: 14),
      DropdownButtonFormField<String>(
        key: ValueKey('${_feature.name}:${selected.providerId}'),
        initialValue: providers.any((item) => item.id == selected.providerId)
            ? selected.providerId
            : null,
        decoration: const InputDecoration(labelText: '提供商'),
        items: [
          for (final item in providers)
            DropdownMenuItem(value: item.id, child: Text(item.label)),
        ],
        onChanged: _busy
            ? null
            : (id) {
                if (id != null) {
                  _saveRoute(selected.copyWith(providerId: id, modelId: ''));
                }
              },
      ),
      if (providers.isEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 10),
          child: Text('请先在 AI 设置中添加提供商和 API Key'),
        ),
      _link(
        '模型',
        selected.modelId.isEmpty ? '点击填写模型 ID' : selected.modelId,
        () async {
          final model = await showAiTextInputDialog(
            context,
            title: '${_feature.label}模型',
            hint: '输入服务商提供的模型 ID',
            initial: selected.modelId,
            maxLines: 1,
          );
          if (model != null) {
            await _saveRoute(selected.copyWith(modelId: model));
          }
        },
        icon: Icons.edit_outlined,
      ),
      if (provider?.models.isNotEmpty == true)
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final model in provider!.models)
              ActionChip(
                label: Text(model),
                onPressed: () => _saveRoute(selected.copyWith(modelId: model)),
              ),
          ],
        ),
      if (_feature == ReaderAiFeature.readAloud) ...[
        _link('音色', selected.voice, () async {
          final voice = await showAiTextInputDialog(
            context,
            title: '语音音色',
            hint: '例如 alloy、nova；须由模型支持',
            initial: selected.voice,
            maxLines: 1,
          );
          if (voice != null && voice.isNotEmpty) {
            await _saveRoute(selected.copyWith(voice: voice));
          }
        }, icon: Icons.record_voice_over_outlined),
        _heading('生成语速 · ${selected.speed.toStringAsFixed(2)}×'),
        Slider(
          value: selected.speed,
          min: .25,
          max: 4,
          divisions: 15,
          label: '${selected.speed.toStringAsFixed(2)}×',
          onChanged: _busy
              ? null
              : (speed) => _saveRoute(selected.copyWith(speed: speed)),
        ),
      ],
      _link(
        '提供商、API Key、授权与预算',
        '打开现有 AI 设置',
        _openSettings,
        icon: Icons.settings_outlined,
      ),
      Text(
        '图片与音频接口未报告完整用量或没有对应费率时，账本显示未知用量或费用；请求次数仍计入现有预算。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (_page) {
      _Page.home => 'AI 功能设置',
      _Page.scene => '本书场景插图',
      _Page.gallery => '本书插图库',
      _Page.route => _feature.label,
    };
    return PopScope(
      canPop: !_busy && _page == _Page.home,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_busy) {
          setState(
            () => _page = _page == _Page.gallery ? _Page.scene : _Page.home,
          );
        }
      },
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .9,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 8, 6),
              child: Row(
                children: [
                  if (_page != _Page.home)
                    IconButton(
                      tooltip: '返回',
                      onPressed: _busy
                          ? null
                          : () => setState(
                              () => _page = _page == _Page.gallery
                                  ? _Page.scene
                                  : _Page.home,
                            ),
                      icon: const Icon(Icons.arrow_back),
                    ),
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭 AI 面板',
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text(_message!),
              ),
            Expanded(
              child: !_loaded
                  ? Center(
                      child: _error == null
                          ? const CircularProgressIndicator()
                          : TextButton(
                              onPressed: _load,
                              child: const Text('重新加载'),
                            ),
                    )
                  : ListView(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        0,
                        20,
                        MediaQuery.viewInsetsOf(context).bottom + 24,
                      ),
                      children: switch (_page) {
                        _Page.home => _home(),
                        _Page.scene => _sceneSettings(),
                        _Page.gallery => _gallery(),
                        _Page.route => _routeSettings(),
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
