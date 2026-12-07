part of '../reader_page.dart';

extension _ReaderPageConfiguration on _ReaderPageState {
  Future<void> _showReaderCharacters() => showReaderCharacterSheet(context, bookName:widget.title,bookAuthor:_bookAuthor,bookUrl:widget.bookId,onPickImage:_pickBackgroundImage);
  Future<void> _showReaderAiFeatures() => showReaderAiFeaturesSheet(context,bookId:widget.bookId,bookName:widget.title,bookAuthor:_bookAuthor,chapterId:_chapter.itemId,chapterTitle:_chapter.title,chapterText:_chapterContent.legacyText,onPurify:_showAiPanel,onChanged:()=>unawaited(_reloadReaderContentSettings()));
  bool _openReaderCharacterAt(Offset globalPosition) {
    final offset = _marksScope?.geometry.chapterOffsetAt(globalPosition);
    final layout = _chapterLayout;
    if(offset==null || layout==null)return false;
    final block = layout.blocks.where((b)=>offset>=b.start && offset<b.end).firstOrNull;
    if(block==null)return false;
    final character = ReaderCharacterStore.instance.characterAt(block.text, offset-block.start);
    if(character==null)return false;
    unawaited(showReaderCharacterCard(context,character:character,onPickImage:_pickBackgroundImage));
    return true;
  }

  Widget _configuredTips({required bool header, Widget? player}) => ReaderConfigurableTips(
    style: _preferences.style, header: header, preset: _effectivePreset, status: _deviceStatus,
    bookTitle: widget.title, chapterTitle: _chapter.title, progress: _chapterProgress(),
    chapterIndex: _index, chapterCount: widget.chapters.length, pageIndex: _pageIndex,
    pageCount: _chapterLayout?.pages.length, playerControl: player, onBack: ()=>Navigator.of(context).pop(),
    showProgress: !_controlsVisible,
  );

  Widget _readerPageProgressControl(ReaderThemePreset preset) {
    final count = _chapterLayout?.pages.length ?? 1;
    return Row(children:[Text('本章',style:TextStyle(color:preset.mutedTextColor)),Expanded(child:Slider(value:_pageIndex.clamp(0,count-1).toDouble(),min:0,max:math.max(1,count-1).toDouble(),divisions:math.max(1,count-1),onChanged:count<2?null:(value)=>_onPageChanged(value.round()))),Text('${_pageIndex+1}/$count',style:TextStyle(color:preset.mutedTextColor))]);
  }
  Future<void> _loadTitleFont(String path) async {
    try {
      final family = path.isEmpty ? null : await ReaderFonts.load(path);
      if (!mounted || _preferences.style.text('titleFont') != path) return;
      _setState(() => _titleFontFamily = family);
    } catch (e) {if(mounted)_showMessage('标题字体读取失败：$e');}
  }
  Future<ReaderPreferences> _loadReaderConfiguration(ReaderPreferences fallback) async {
    _menuSettings = await ReaderMenuSettings.load();
    await ReaderContentConfig.load();
    await ReaderStyleStore.instance.load();
    try {await ReaderHighlightRuleStore.instance.load();} catch (e) {if(mounted)_showMessage('高亮规则读取失败：$e');}
    ReaderHighlightRuleStore.instance.addListener(_onRuleConfigurationChanged);
    _bookAuthor = widget.shelfItem?.author ?? '';
    if (ImportedBookStore.isLocalBookId(widget.bookId)) {
      final book = await ImportedBookStore.instance.book(widget.bookId);
      _isEpub = book?.format == 'epub';
      _bookAuthor = book?.author ?? _bookAuthor;
    }
    await ReaderCharacterStore.instance.load();
    final profile = await ReaderCharacterStore.instance.ensureProfile(bookName:widget.title,bookAuthor:_bookAuthor,latestBookUrl:widget.bookId);
    ReaderCharacterStore.instance.setActiveWork(profile.workKey);
    ReaderCharacterStore.instance.addListener(_onRuleConfigurationChanged);
    _epubLayout = await ReaderEpubLayoutPreferences.load(widget.bookId);
    return ReaderStyleStore.instance.resolve(widget.bookId, fallback);
  }

  void _onRuleConfigurationChanged() {
    if (!mounted || !_preferencesReady) return;
    _captureScrollProgress(updateTextOffset: true);
    _setState(() => _chapterLayout = null);
  }

  void _syncKeepLight() {
    _keepLightTimer?.cancel();
    final seconds = _menuSettings.integer('keep_light', _preferences.keepScreenOn ? -1 : 0);
    unawaited(_device.keepScreenOn(_autoRead.isActive || seconds != 0));
    if (seconds > 0 && !_autoRead.isActive) {
      _keepLightTimer = Timer(Duration(seconds: seconds), () {if(mounted)unawaited(_device.keepScreenOn(false));});
    }
  }

  void _changeMenuSettings(ReaderMenuSettings settings) {
    final previous = _menuSettings;
    _captureScrollProgress(updateTextOffset: true);
    _setState(() => _menuSettings = settings);
    unawaited(settings.save().catchError((Object e) {if(mounted)_showMessage('菜单设置保存失败：$e');}));
    if (previous.integer('doubleHorizontalPage') != settings.integer('doubleHorizontalPage')) {
      _previewPreferences(_preferences.copyWith(style: _preferences.style.update({'doubleHorizontalPage': settings.integer('doubleHorizontalPage')})));
      unawaited(_savePreferences());
    }
    if(previous.text('readThemeMode.v1') != settings.text('readThemeMode.v1')) _applyReaderTheme(settings.text('readThemeMode.v1'));
    _syncKeepLight();
    _syncVolumeKeyEnabled();
    _syncSystemBars();
    unawaited(_device.configureReader(
      orientation: settings.integer('screenOrientation'),
      bodyToCutout: settings.flag('readBodyToLh', true),
      avoidCutout: settings.flag('paddingDisplayCutouts'),
    ));
  }

  Future<void> _selectReaderTool(ReaderBottomTool tool) async {
    switch (tool) {
      case ReaderBottomTool.catalog: await _showDirectory();
      case ReaderBottomTool.readAloud: await _openListening();
      case ReaderBottomTool.interfaceSettings: await _showAppearanceSettings();
      case ReaderBottomTool.more: await showReaderMoreConfigSheet(context:context,preset:_effectivePreset,settings:_menuSettings,onChanged:_changeMenuSettings,onToolSelected:(tool)=>unawaited(_selectReaderTool(tool)),onPageTurning:()=>unawaited(_showReaderPageTurning()));
      case ReaderBottomTool.pageTurning: await _showReaderPageTurning();
      case ReaderBottomTool.content: await showReaderContentSettingsSheet(context:context,preset:_effectivePreset,bookId:widget.bookId,onChanged:()=>unawaited(_reloadReaderContentSettings()),onReplacement:()=>unawaited(_showTextReplacement()),epub:_isEpub);
      case ReaderBottomTool.floating: await showReaderFloatingSettingsSheet(context:context,preset:_effectivePreset,settings:_menuSettings,onChanged:_changeMenuSettings,style:_preferences.style,onStyleChanged:(style){_previewPreferences(_preferences.copyWith(style:style));unawaited(_savePreferences());});
      case ReaderBottomTool.characters: await _showReaderCharacters();
      case ReaderBottomTool.scroll: await _toggleAutoTurn();
      case ReaderBottomTool.ai: await _showReaderAiFeatures();
    }
  }

  Future<void> _showReaderPageTurning() => showReaderPageTurningSettingsSheet(context:context,preset:_effectivePreset,settings:_menuSettings,onChanged:_changeMenuSettings,pageSettings:StatefulBuilder(builder:(context,setLocal)=>ReaderTurnSettings(value:_preferences,onChanged:(value){_previewPreferences(value);setLocal((){});unawaited(_savePreferences());})));

  Future<void> _reloadReaderContentSettings() async {
    _epubLayout = await ReaderEpubLayoutPreferences.load(widget.bookId);
    final content = _chapterContent;
    _captureScrollProgress(updateTextOffset:true);
    final replacement = await _replaceContent(content,_chapter.title);
    if(!mounted || !identical(content,_chapterContent))return;
    _setState((){_replacement=replacement;_chapterLayout=null;});
  }

  Future<void> _readerFloatingAction(String action) async {
    switch(action){
      case 'search': await _showFullSearch();
      case 'replace': await _showTextReplacement();
      case 'read_aloud': await _openListening();
      case 'auto_scroll': await _toggleAutoTurn();
      case 'ai_purify': _showAiPanel();
      case 'ai_characters': await _showReaderCharacters();
      case 'ai_settings': await _showReaderAiFeatures();
    }
  }
  void _selectReaderTheme(String mode) {
    _changeMenuSettings(_menuSettings.update({'readThemeMode.v1':mode}));
    _applyReaderTheme(mode);
  }
  void _applyReaderTheme(String mode) {
    final dark = mode == 'night' || (mode == 'follow' && MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    _previewPreferences(_preferences.copyWith(themePreset:dark?ReaderThemePreset.dark:_dayTheme));
    unawaited(_savePreferences());
  }
  void _selectReaderAnimation(int index) {
    final styles=[ReaderPageTurnStyle.cover,ReaderPageTurnStyle.slide,ReaderPageTurnStyle.curl,ReaderPageTurnStyle.none];
    _previewPreferences(index==3?_preferences.copyWith(pageMode:ReaderPageMode.scroll):_preferences.copyWith(pageMode:ReaderPageMode.paged,pageTurnStyle:styles[index==4?3:index.clamp(0,2)]));
    unawaited(_savePreferences());
  }
}
