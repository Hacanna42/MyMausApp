import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../app_language.dart';
import '../chat/model_sheet.dart';
import '../chat/threads_sheet.dart';
import '../protocol.dart';
import '../section_tabs.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'activity.dart';
import 'apps.dart';
import 'bot_appearance.dart';
import 'bot_data.dart';
import 'profile_instructions.dart';
import 'profile_rules.dart';
import 'profile_ui.dart';
import 'routines.dart';

enum BotProfileTab {
  threads('스레드', 'Threads'),
  activity('최근 일', 'Recent'),
  routines('루틴', 'Routines'),
  model('모델', 'Model'),
  settings('설정', 'Settings');

  const BotProfileTab(this._ko, this._en);
  final String _ko;
  final String _en;
  String get label => tr(_ko, _en);
}

/// A bot's profile and management sections. Picking a thread returns its id.
class BotProfilePage extends StatefulWidget {
  const BotProfilePage({
    super.key,
    required this.store,
    required this.botId,
    this.threadId,
    this.api,
    this.initialTab = BotProfileTab.settings,
  });
  final Workspace store;
  final String botId;
  final String? threadId;
  final BotProfileTab initialTab;

  /// Replaces the store's client in tests.
  final MausApi? api;

  @override
  State<BotProfilePage> createState() => _BotProfilePageState();
}

typedef Skill = ({String name, String description, bool enabled, bool library});

class _BotProfilePageState extends State<BotProfilePage> {
  late BotProfileTab _tab = widget.initialTab;
  late final _visited = {_tab};
  final name = TextEditingController();
  final title = TextEditingController();
  late final MausApi? _openedApi;
  String _savedName = '';
  String _savedTitle = '';
  Selection? _savedModel;
  Selection? draft;
  List<Engine>? engines;
  String? enginesError;
  List<Skill>? skills;
  List<Skill>? library;
  String? skillsError;
  bool _enginesRequested = false;
  bool _skillsRequested = false;
  bool savingIdentity = false;
  bool savingModel = false;
  bool uploading = false;
  bool changedOnComputer = false;
  bool settingUp = false;
  final _togglingSkills = <String>{};

  MausApi? get _api => widget.api ?? widget.store.api;
  bool get _sameConnection => identical(_openedApi, _api);
  Json? get bot => widget.store.bots[widget.botId];
  String get _path => '/api/bots/${routeId(widget.botId)}';

  void _selectTab(BotProfileTab tab) {
    if (_tab == tab) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _visited.add(tab);
      _tab = tab;
    });
    _loadTabData();
  }

  @override
  void initState() {
    super.initState();
    _openedApi = _api;
    _savedName = name.text = field(bot, 'name') ?? '';
    _savedTitle = title.text = field(bot, 'title') ?? '';
    _savedModel = draft = bot == null ? null : selectionOf(bot);
    name.addListener(_redraw);
    title.addListener(_redraw);
    widget.store.addListener(_sync);
    _loadTabData();
  }

  @override
  void dispose() {
    widget.store.removeListener(_sync);
    name.dispose();
    title.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  /// Follows edits made on the computer. A field the person has not touched
  /// takes the new value; a field they have changed keeps their draft and
  /// raises the "changed on computer" note instead.
  void _sync() {
    final current = bot;
    if (current == null || !mounted || !_sameConnection) return;
    _loadTabData();
    var conflict = false;
    String follow(TextEditingController input, String saved, String latest) {
      if (latest == saved) return saved;
      if (input.text == saved) {
        input.text = latest;
      } else {
        conflict = true;
      }
      return latest;
    }

    _savedName = follow(name, _savedName, field(current, 'name') ?? '');
    _savedTitle = follow(title, _savedTitle, field(current, 'title') ?? '');
    final model = selectionOf(current);
    if (model != _savedModel) {
      if (draft == _savedModel) {
        draft = model;
      } else {
        conflict = true;
      }
      _savedModel = model;
    }
    changedOnComputer = changedOnComputer || conflict;
  }

  void _reloadFromComputer() => setState(() {
    name.text = _savedName;
    title.text = _savedTitle;
    draft = _savedModel;
    changedOnComputer = false;
  });

  void _loadTabData() {
    if (bot == null || _api == null || !_sameConnection) return;
    if (_tab == BotProfileTab.model && !_enginesRequested) {
      _enginesRequested = true;
      unawaited(_loadEngines());
    }
    if (_tab == BotProfileTab.settings && !_skillsRequested) {
      _skillsRequested = true;
      unawaited(_loadSkills());
      // Which approval levels fit depends on the bot's engine.
      if (widget.store.instances == null && widget.store.connected) {
        unawaited(
          widget.store.loadInstances().then<void>(
            (_) {},
            onError: (Object _) {},
          ),
        );
      }
    }
  }

  Future<void> _loadEngines() async {
    try {
      final result = await requireApi(
        widget.store,
        widget.api,
      ).call('GET', '/api/instances');
      if (mounted && _sameConnection) {
        setState(() => engines = parseEngines(result));
      }
    } catch (failure) {
      if (mounted && _sameConnection) {
        setState(
          () => enginesError = featureFailure(
            failure,
            forbidden: tr(
              '이 연결에서는 모델 목록을 볼 수 없어요.',
              'This connection can\'t view the model list.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _loadSkills() async {
    try {
      final thread = widget.threadId ?? field(bot, 'threadId');
      final result = await requireApi(
        widget.store,
        widget.api,
      ).call('GET', '$_path/skills', query: {'threadId': ?thread});
      if (mounted && _sameConnection) {
        final installed = parseSkills(result);
        setState(() {
          skills = installed;
          library = result['library'] is List
              ? parseAvailableSkills(result, installed)
              : null;
        });
      }
    } catch (failure) {
      if (mounted && _sameConnection) {
        setState(
          () => skillsError = featureFailure(
            failure,
            forbidden: tr(
              '이 연결에서는 스킬 목록을 볼 수 없어요.',
              'This connection can\'t view the skill list.',
            ),
            missing: tr(
              '이 버전의 OpenMausBot은 휴대폰에 스킬 목록을 표시하지 않아요.',
              "This version of OpenMausBot doesn't show skills on your phone.",
            ),
          ),
        );
      }
    }
  }

  Future<Json?> _patch(String path, Json body, String failed) async {
    final api = _openedApi;
    if (api == null || !_sameConnection) return null;
    try {
      final result = await api.call('PATCH', path, body: body);
      if (!mounted || !_sameConnection) return null;
      return object(result['bot']) ?? {'id': widget.botId, ...body};
    } catch (failure) {
      if (mounted && _sameConnection) {
        notice(
          context,
          '$failed ${featureFailure(failure, forbidden: tr('이 연결에서는 봇 설정을 바꿀 권한이 없어요.', 'This connection can\'t change bot settings.'), missing: tr('이 봇을 찾을 수 없거나 이 컴퓨터 버전에서 바꿀 수 없는 설정이에요.', 'Can\'t find this bot, or this computer\'s version can\'t change this setting.'))}',
        );
      }
      return null;
    }
  }

  bool get _identityDirty =>
      name.text != _savedName || title.text != _savedTitle;

  String? get _identityProblem =>
      nameProblem(name.text) ?? titleProblem(title.text);

  Future<void> _saveIdentity() async {
    if (savingIdentity || !_identityDirty || _identityProblem != null) return;
    final body = {
      if (name.text != _savedName) 'name': name.text.trim(),
      if (title.text != _savedTitle) 'title': title.text.trim(),
    };
    setState(() => savingIdentity = true);
    final saved = await _patch(
      '$_path/profile',
      body,
      tr('저장하지 못했어요.', 'Couldn\'t save.'),
    );
    if (saved != null) {
      _savedName = name.text =
          field(saved, 'name') ?? body['name'] ?? _savedName;
      _savedTitle = title.text =
          field(saved, 'title') ?? body['title'] ?? _savedTitle;
      changedOnComputer = false;
      applyBot(widget.store, saved);
    }
    if (mounted) setState(() => savingIdentity = false);
  }

  Future<void> _applyModel() async {
    final selection = draft;
    if (selection == null || savingModel) return;
    final thread =
        widget.threadId ?? field(bot, 'threadId') ?? field(bot, 'mainThreadId');
    final model = selectionJson(selection);
    setState(() => savingModel = true);
    final saved = await _patch(
      thread == null ? '$_path/model' : '$_path/tasks/${routeId(thread)}',
      thread == null
          ? model
          : {
              'modelSelection': model,
              'updateBotDefault': true,
              'requireAvailableModel': true,
            },
      tr('모델을 바꾸지 못했어요.', 'Couldn\'t change the model.'),
    );
    if (!mounted) return;
    if (saved != null) {
      if (object(saved['modelSelection']) != null) {
        _savedModel = draft = selectionOf(saved);
        applyBot(widget.store, saved);
      } else {
        notice(
          context,
          tr(
            '모델이 저장됐는지 확인할 수 없어요. 프로필을 다시 열어 주세요.',
            'Could not confirm the saved model. Reopen this profile.',
          ),
        );
      }
    }
    setState(() => savingModel = false);
  }

  bool _can(String botField) => widget.store.abilities.botField(botField);

  /// Saves one of the settings the computer keeps for its owner.
  Future<bool> _set(Json body, String failed) async {
    if (settingUp) return false;
    setState(() => settingUp = true);
    final saved = await _patch(_path, body, failed);
    if (saved != null) applyBot(widget.store, saved);
    if (mounted) setState(() => settingUp = false);
    return saved != null;
  }

  Future<void> _makeChief(Json current) async {
    final name = field(current, 'name') ?? tr('이 봇', 'this bot');
    final before = widget.store.bots.values
        .where(
          (other) =>
              other['chiefOfStaff'] == true &&
              field(other, 'section') == field(current, 'section'),
        )
        .firstOrNull;
    final sure = await confirm(
      context,
      title: tr('비서실장으로 지정할까요?', 'Make this the chief of staff?'),
      body: before == null
          ? tr(
              '$name이(가) 다른 봇에게 일을 나누고 새 봇을 만들 수 있어요.',
              '$name can hand work to other bots and create new ones.',
            )
          : tr(
              '지금 비서실장인 ${field(before, 'name') ?? '봇'} 대신 $name이(가) 맡아요.',
              '$name takes over from ${field(before, 'name') ?? 'the current one'}.',
            ),
      action: tr('지정', 'Make chief'),
    );
    if (!sure || !mounted) return;
    final saved = await _set({
      'chiefOfStaff': true,
    }, tr('비서실장을 바꾸지 못했어요.', "Couldn't change the chief of staff."));
    // The bot it replaced loses the role in the same change.
    if (saved) unawaited(widget.store.refresh().catchError((Object _) {}));
  }

  Future<void> _pickApproval(Json current) async {
    final mode = approvalModeOf(current);
    final driver = objects(widget.store.instances)
        .where((row) => row['instanceId'] == selectionOf(current).instanceId)
        .map((row) => field(row, 'driverKind'))
        .firstOrNull;
    final chosen = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final option in approvalChoices(driver, mode))
                ListTile(
                  selected: option == mode,
                  title: Text(approvalLabel(option)),
                  subtitle: Text(approvalDetail(option)),
                  trailing: option == mode ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(sheet, option),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || chosen == mode || !mounted) return;
    final onThisComputer = chosen == 'auto' && placeOf(current) == 'local';
    if (chosen == 'full' || onThisComputer) {
      final sure = await confirm(
        context,
        title: tr(
          '${approvalLabel(chosen)}(으)로 바꿀까요?',
          'Switch to ${approvalLabel(chosen)}?',
        ),
        body: onThisComputer
            ? tr(
                '이 봇은 컴퓨터의 화면과 키보드를 직접 써요. 자동으로 바꾸면 묻지 않고 조작할 수 있어요.',
                "This bot uses your computer's own screen and keyboard. On Auto it can act there without asking.",
              )
            : tr(
                '파일 삭제나 명령 실행도 묻지 않고 해요. 신뢰하는 봇에만 켜 주세요.',
                'It deletes files and runs commands without asking. Enable it only for bots you trust.',
              ),
        action: tr('바꾸기', 'Switch'),
      );
      if (!sure || !mounted) return;
    }
    final failed = tr('승인 방식을 바꾸지 못했어요.', "Couldn't change approvals.");
    final saved = await _set({
      'approvalMode': chosen,
      if (onThisComputer) 'acknowledgeLocalAuto': true,
    }, failed);
    // Threads keep the level they started with, so the one on screen has to
    // take the bot's new level too.
    final thread = widget.threadId ?? field(bot, 'threadId');
    if (!saved || thread == null || !mounted) return;
    final updated = await _patch('$_path/tasks/${routeId(thread)}', {
      'refreshPermissions': true,
      if (onThisComputer) 'acknowledgeLocalAuto': true,
    }, failed);
    if (updated != null) applyBot(widget.store, updated);
  }

  Future<void> _editFolder(Json current) async {
    final folder = folderOf(current);
    final typed = await askText(
      context,
      title: tr('작업 폴더', 'Work folder'),
      message: tr(
        '컴퓨터에 있는 폴더의 전체 경로를 적어 주세요. 비워 두면 전용 작업 공간을 써요.',
        "Enter the full path of a folder on the computer. Leave it empty to use the bot's own workspace.",
      ),
      initial: folder ?? '',
      hint: '/Users/me/project',
      maxLength: null,
      keyboard: TextInputType.url,
    );
    if (typed == null || typed == (folder ?? '') || !mounted) return;
    await _set({
      'cwd': typed.isEmpty ? null : typed,
    }, tr('작업 폴더를 바꾸지 못했어요.', "Couldn't change the work folder."));
  }

  Future<void> _toggleSkill(Skill skill, bool enabled) async {
    final api = _openedApi;
    if (api == null || !_sameConnection || !_togglingSkills.add(skill.name)) {
      return;
    }
    setState(() {});
    try {
      final result = await api.call(
        'PATCH',
        '$_path/skills/${routeId(skill.name)}',
        body: {'enabled': enabled},
      );
      final now = object(result['skill'])?['enabled'] ?? enabled;
      if (!mounted || !_sameConnection) return;
      setState(
        () => skills = [
          for (final row in skills ?? const <Skill>[])
            row.name == skill.name
                ? (
                    name: row.name,
                    description: row.description,
                    enabled: now == true,
                    library: row.library,
                  )
                : row,
        ],
      );
    } catch (failure) {
      if (mounted && _sameConnection) {
        notice(
          context,
          featureFailure(
            failure,
            forbidden: tr(
              '이 연결에서는 스킬을 켜고 끌 수 없어요.',
              "This connection can't turn skills on or off.",
            ),
          ),
        );
      }
    } finally {
      _togglingSkills.remove(skill.name);
      if (mounted) setState(() {});
    }
  }

  Future<void> _upload() async {
    final api = _openedApi;
    if (uploading || api == null || !_sameConnection) return;
    final XFile? file;
    try {
      file = await ImagePicker().pickImage(source: ImageSource.gallery);
    } catch (_) {
      if (mounted && _sameConnection) {
        notice(context, tr('사진을 열 수 없어요.', 'Can\'t open photos.'));
      }
      return;
    }
    if (file == null || !mounted || !_sameConnection) return;
    final mime = avatarMime(file.name) ?? avatarMime(file.mimeType ?? '');
    if (mime == null) {
      notice(
        context,
        tr(
          'PNG, JPEG, GIF, WebP 사진만 쓸 수 있어요.',
          'Only PNG, JPEG, GIF, and WebP photos work.',
        ),
      );
      return;
    }
    setState(() => uploading = true);
    try {
      if (await file.length() > avatarMaxBytes) {
        throw FormatException(
          tr(
            '사진이 너무 커요. 10MB 이하로 골라 주세요.',
            'The photo is too big. Pick one 10 MB or smaller.',
          ),
        );
      }
      final bytes = await file.readAsBytes();
      if (!mounted || !_sameConnection) return;
      final stored = await api.uploadImage(mime, bytes);
      if (!mounted || !_sameConnection) return;
      final url = avatarUrlFromPath(field(stored, 'path') ?? '');
      if (url == null) {
        throw FormatException(
          tr('올린 사진을 쓸 수 없어요.', 'Can\'t use the uploaded photo.'),
        );
      }
      final crop = field(bot, 'avatarCrop') ?? 'mascot';
      final saved = await _patch('$_path/profile', {
        'avatarUrl': url,
        'avatarCrop': crop == 'mascot' ? 'circle' : crop,
      }, tr('사진을 바꾸지 못했어요.', 'Couldn\'t change the photo.'));
      if (saved != null) applyBot(widget.store, saved);
    } catch (failure) {
      if (mounted && _sameConnection) notice(context, readable(failure));
    } finally {
      if (mounted) setState(() => uploading = false);
    }
  }

  Future<void> _avatar(Json body) async {
    setState(() => uploading = true);
    final saved = await _patch(
      '$_path/profile',
      body,
      tr('사진을 바꾸지 못했어요.', 'Couldn\'t change the photo.'),
    );
    if (saved != null) applyBot(widget.store, saved);
    if (mounted) setState(() => uploading = false);
  }

  Future<void> _appearance(Json current) async {
    final chosen = await pickBotAppearance(context, current);
    if (!mounted || chosen == null || !_sameConnection) return;
    setState(() => uploading = true);
    final saved = await _patch(_path, {
      ...chosen,
      'avatarCrop': 'mascot',
    }, tr('외형을 저장하지 못했어요.', 'Couldn\'t save the look.'));
    if (!mounted) return;
    if (saved != null) {
      applyBot(widget.store, saved);
    }
    setState(() => uploading = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final current = bot;
      return Scaffold(
        appBar: AppBar(title: Text(tr('에이전트 프로필', 'Agent profile'))),
        body: !_sameConnection
            ? StateMessage(
                icon: Icons.link_off,
                text: tr(
                  '연결된 컴퓨터가 바뀌었어요. 봇 프로필을 다시 열어 주세요.',
                  'You switched computers. Open the bot profile again.',
                ),
              )
            : current == null
            ? StateMessage(
                icon: Icons.person_off_outlined,
                text: tr(
                  '이 봇을 찾을 수 없어요. 컴퓨터에서 지워졌거나 숨겨졌을 수 있어요.',
                  'Can\'t find this bot. It may have been deleted or hidden on the computer.',
                ),
              )
            : SafeArea(
                top: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: LayoutBuilder(
                      builder: (context, bounds) => Column(
                        children: [
                          _profileHeader(
                            current,
                            compact: bounds.maxHeight < 420,
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                            child: SectionTabs(
                              labels: [
                                for (final tab in BotProfileTab.values)
                                  tab.label,
                              ],
                              selected: _tab.index,
                              onSelected: (index) =>
                                  _selectTab(BotProfileTab.values[index]),
                            ),
                          ),
                          Expanded(
                            child: IndexedStack(
                              index: _tab.index,
                              sizing: StackFit.expand,
                              children: [
                                for (final tab in BotProfileTab.values)
                                  if (_visited.contains(tab))
                                    _panel(tab, current)
                                  else
                                    const SizedBox.shrink(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
      );
    },
  );

  Widget _profileHeader(Json current, {required bool compact}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final label = field(current, 'title')?.trim() ?? '';
    final identity = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: compact
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Text(
          field(current, 'name') ?? tr('에이전트', 'Agent'),
          textAlign: compact ? TextAlign.start : TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: compact
              ? theme.textTheme.titleMedium
              : theme.textTheme.headlineSmall,
        ),
        if (label.isNotEmpty && !compact)
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
    final avatar = DecoratedBox(
      decoration: BoxDecoration(
        color: softSurface(context, strength: .055),
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(compact ? 14 : 26),
      ),
      child: Padding(
        padding: EdgeInsets.all(compact ? 6 : 10),
        child: BotAvatar(
          store: widget.store,
          bot: current,
          size: compact ? 32 : 72,
        ),
      ),
    );
    final edit = IconButton.filledTonal(
      tooltip: tr('프로필 편집', 'Edit profile'),
      onPressed: () => _selectTab(BotProfileTab.settings),
      icon: const Icon(Icons.edit_outlined, size: 19),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 2),
      child: compact
          ? Row(
              spacing: 12,
              children: [
                avatar,
                Expanded(child: identity),
                edit,
              ],
            )
          : Column(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    avatar,
                    Positioned(bottom: -5, right: -15, child: edit),
                  ],
                ),
                const SizedBox(height: 10),
                identity,
              ],
            ),
    );
  }

  Widget _panel(BotProfileTab tab, Json current) {
    if (_api == null &&
        (tab == BotProfileTab.model || tab == BotProfileTab.settings)) {
      return StateMessage(
        icon: Icons.cloud_off_outlined,
        text: tr(
          '컴퓨터에 연결한 뒤 설정을 열어 주세요.',
          'Connect to your computer, then open settings.',
        ),
      );
    }
    final thread =
        widget.threadId ??
        field(current, 'threadId') ??
        field(current, 'mainThreadId');
    final chat = thread == null
        ? null
        : Conversation(
            widget.botId,
            thread,
            field(current, 'name') ?? tr('에이전트', 'Agent'),
            room: false,
          );
    return switch (tab) {
      BotProfileTab.threads =>
        chat == null
            ? StateMessage(
                icon: Icons.forum_outlined,
                text: tr('표시할 스레드가 없어요.', 'No threads to show.'),
              )
            : ThreadList(
                store: widget.store,
                chat: chat,
                showHeading: false,
                onOpen: (thread) => Navigator.pop(context, thread),
              ),
      BotProfileTab.activity => ActivityPage(
        store: widget.store,
        botId: widget.botId,
        api: widget.api,
        embedded: true,
      ),
      BotProfileTab.routines => RoutinesPage(
        store: widget.store,
        botId: widget.botId,
        api: widget.api,
        embedded: true,
      ),
      BotProfileTab.model => _form(tab, [
        if (widget.threadId != null && chat != null)
          FormSection(
            title: tr('이 스레드', 'This thread'),
            children: [
              ListTile(
                leading: const Icon(Icons.tune_outlined),
                title: Text(modelLabel(widget.store, chat)),
                subtitle: Text(
                  tr(
                    '이 스레드의 모델과 추론 강도',
                    'Model and reasoning effort for this thread',
                  ),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showModelPicker(context, widget.store, chat),
              ),
            ],
          ),
        _model(current),
      ]),
      BotProfileTab.settings => _form(tab, [
        // An older computer refuses a role change from a phone, so the
        // button then explains where to make it.
        FormSection(
          children: [
            if (current['chiefOfStaff'] == true)
              ListTile(
                leading: const Icon(Icons.badge_outlined),
                title: Text(tr('비서실장', 'Chief of staff')),
                trailing: const Icon(Icons.check),
              )
            else
              ListTile(
                enabled: !settingUp,
                leading: const Icon(Icons.badge_outlined),
                title: Text(tr('비서실장으로 지정', 'Make chief of staff')),
                onTap: _can('chiefOfStaff')
                    ? () => _makeChief(current)
                    : () => showComputerOnly(
                        context,
                        tr('비서실장 지정', 'the chief of staff setting'),
                      ),
              ),
          ],
        ),
        _identity(),
        _appearanceControls(current),
        FormSection(
          title: tr('봇 관리', 'Manage bot'),
          children: [
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(tr('이 봇이 하는 일', 'What this bot does')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => ActivityPage(
                    store: widget.store,
                    botId: widget.botId,
                    api: widget.api,
                  ),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.table_chart_outlined),
              title: Text(tr('봇 데이터', 'Bot data')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => BotDataPage(
                    store: widget.store,
                    api: requireApi(widget.store, widget.api),
                    botId: widget.botId,
                  ),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.apps_outlined),
              title: Text(tr('앱 접근 권한', 'App access')),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => ConnectedAppsPage(
                    store: widget.store,
                    botId: widget.botId,
                    api: widget.api,
                  ),
                ),
              ),
            ),
          ],
        ),
        _instructions(current),
        _howItWorks(current),
        _skills(),
      ]),
    };
  }

  Widget _form(BotProfileTab tab, List<Widget> children) => ListView(
    key: ValueKey(tab),
    primary: false,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
    children: [
      if (changedOnComputer)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: ChangedOnComputerBanner(
            text: tr(
              '컴퓨터에서 이 봇의 설정이 바뀌었어요. 저장하면 내가 고친 내용으로 덮어써요.',
              'This bot\'s settings changed on the computer. Saving replaces them with your edits.',
            ),
            onReload: _reloadFromComputer,
          ),
        ),
      ...children,
    ],
  );

  Widget _appearanceControls(Json current) {
    final hasImage = field(current, 'avatarUrl') != null;
    final crop = field(current, 'avatarCrop') ?? 'mascot';
    return FormSection(
      title: tr('프로필 이미지', 'Profile picture'),
      children: [
        ListTile(
          leading: uploading
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.photo_library_outlined),
          title: Text(
            uploading
                ? tr('올리는 중…', 'Uploading…')
                : tr('사진 올리기', 'Upload photo'),
          ),
          onTap: uploading ? null : _upload,
        ),
        ListTile(
          leading: const Icon(Icons.palette_outlined),
          title: Text(tr('외형 바꾸기', 'Change look')),
          trailing: const Icon(Icons.chevron_right),
          onTap: uploading ? null : () => _appearance(current),
        ),
        if (hasImage) ...[
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: Text(tr('기본 모양으로', 'Use default look')),
            onTap: uploading
                ? null
                : () => _avatar({'avatarUrl': null, 'avatarCrop': 'mascot'}),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 6,
              children: [
                for (final option in avatarCrops.skip(1))
                  ChoiceChip(
                    label: Text(cropLabel(option)),
                    selected: crop == option,
                    onSelected: uploading || crop == option
                        ? null
                        : (_) => _avatar({'avatarCrop': option}),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _identity() {
    final problem = _identityDirty ? _identityProblem : null;
    return FormSection(
      children: [
        ExpansionTile(
          leading: const Icon(Icons.badge_outlined),
          title: Text(tr('이름과 라벨', 'Name and label')),
          subtitle: Text(
            _savedTitle.isEmpty ? tr('라벨 추가', 'Add a label') : _savedTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          shape: const Border(),
          collapsedShape: const Border(),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: name,
                maxLength: nameLimit,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: tr('이름', 'Name'),
                  filled: false,
                  border: InputBorder.none,
                  counterText: '',
                ),
              ),
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: title,
                maxLength: titleLimit,
                decoration: InputDecoration(
                  labelText: tr('라벨', 'Label'),
                  hintText: tr('예: 리서처, 일정 비서', 'e.g. Researcher, Scheduler'),
                  filled: false,
                  border: InputBorder.none,
                  counterText: '',
                ),
              ),
            ),
            if (problem != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
                child: Text(
                  problem,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed:
                      _identityDirty && problem == null && !savingIdentity
                      ? _saveIdentity
                      : null,
                  child: Text(
                    savingIdentity ? tr('저장 중…', 'Saving…') : tr('저장', 'Save'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _instructions(Json current) {
    final soul = field(current, 'soul');
    return FormSection(
      title: tr('지시사항', 'Instructions'),
      footer: soul == null
          ? tr(
              '지시사항을 보려면 컴퓨터의 OpenMausBot에서 봇 프로필을 열어 주세요.',
              'Open the bot profile in OpenMausBot on your computer to view its instructions.',
            )
          : null,
      children: [
        ListTile(
          enabled: soul != null,
          title: Text(
            soul == null || soul.trim().isEmpty
                ? tr('아직 지시사항이 없어요.', 'No instructions yet.')
                : soul.trim(),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: soul == null || soul.trim().isEmpty ? quiet : null,
          ),
          trailing: const Icon(Icons.edit_outlined),
          onTap: soul == null
              ? null
              : () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => InstructionsPage(
                      store: widget.store,
                      botId: widget.botId,
                      api: widget.api,
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _model(Json current) {
    final list = engines;
    final saved = _savedModel ?? selectionOf(current);
    final selected = draft ?? saved;
    final busy = botBusy(current);
    final footer = tr(
      '엔진 계정과 API 키는 컴퓨터에만 저장해요. 생각 깊이를 자동으로 설정하면 엔진이 정해요.',
      'Engine accounts and API keys stay on your computer. Set thinking depth to Auto to let the engine choose.',
    );
    if (list == null) {
      return FormSection(
        title: tr('봇 기본 모델', 'Bot\'s default model'),
        footer: footer,
        children: [
          enginesError == null
              ? const Padding(
                  padding: EdgeInsets.all(18),
                  child: Center(child: CircularProgressIndicator()),
                )
              : NoteLine(enginesError!, icon: Icons.info_outline),
        ],
      );
    }
    final choices = engineChoices(list, saved);
    final engine = list
        .where((item) => item.id == selected.instanceId)
        .firstOrNull;
    final models = modelChoices(engine, selected.model);
    final note = modelNote(busy: busy, engine: engine);
    final efforts = engine?.effortLevels ?? const <String>[];
    return FormSection(
      title: tr('봇 기본 모델', 'Bot\'s default model'),
      footer: footer,
      children: [
        if (choices.isEmpty)
          NoteLine(
            tr(
              '사용할 수 있는 엔진이 없어요. 컴퓨터에서 엔진을 설정해 주세요.',
              'No engines available. Set one up on the computer.',
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
            child: DropdownButtonFormField<String>(
              initialValue: choices.any((e) => e.id == selected.instanceId)
                  ? selected.instanceId
                  : null,
              isExpanded: true,
              decoration: InputDecoration(labelText: tr('엔진', 'Engine')),
              hint: Text(tr('엔진 고르기', 'Choose an engine')),
              items: [
                for (final item in choices)
                  DropdownMenuItem(value: item.id, child: Text(item.label)),
              ],
              onChanged: busy
                  ? null
                  : (id) {
                      final next = choices.where((e) => e.id == id).firstOrNull;
                      if (next != null) {
                        setState(() => draft = engineDefaults(next, saved));
                      }
                    },
            ),
          ),
          if (models.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: DropdownButtonFormField<String>(
                key: ValueKey('model-${selected.instanceId}'),
                initialValue: models.any((m) => m.id == selected.model)
                    ? selected.model
                    : null,
                isExpanded: true,
                decoration: InputDecoration(labelText: tr('모델', 'Model')),
                items: [
                  for (final item in models)
                    DropdownMenuItem(value: item.id, child: Text(item.label)),
                ],
                onChanged: busy
                    ? null
                    : (id) => setState(
                        () => draft = (
                          instanceId: selected.instanceId,
                          model: id ?? selected.model,
                          effort: selected.effort,
                        ),
                      ),
              ),
            ),
          if (efforts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('생각 깊이', 'Thinking depth'), style: quiet),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final level in <String?>[null, ...efforts])
                        ChoiceChip(
                          label: Text(effortLabel(level)),
                          selected: selected.effort == level,
                          onSelected: busy
                              ? null
                              : (_) => setState(
                                  () => draft = (
                                    instanceId: selected.instanceId,
                                    model: selected.model,
                                    effort: level,
                                  ),
                                ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          if (note != null) NoteLine(note, icon: Icons.info_outline),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
            child: Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed:
                    !savingModel &&
                        canApplyModel(
                          loaded: true,
                          busy: busy,
                          engine: engine,
                          draft: selected,
                          saved: saved,
                        )
                    ? _applyModel
                    : null,
                child: Text(
                  savingModel
                      ? tr('바꾸는 중…', 'Changing…')
                      : tr('모델 적용', 'Apply model'),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _howItWorks(Json current) {
    final botName = field(current, 'name') ?? tr('이 봇', 'this bot');
    final mode = approvalModeOf(current);
    final place = placeOf(current);
    final backend = field(current, 'cloudBackend');
    final folder = folderOf(current);
    return FormSection(
      title: tr('작동 방식', 'How it works'),
      footer: _can('approvalMode')
          ? tr(
              '승인 방식은 지금 스레드와 새 스레드에 적용돼요. 일하는 곳은 컴퓨터에서 바꿀 수 있어요.',
              'Approval applies to this thread and new ones. Change where it works on your computer.',
            )
          : tr(
              '컴퓨터의 OpenMausBot에서 승인 방식과 작업 환경, 작업 폴더를 바꿀 수 있어요.',
              'Use OpenMausBot on your computer to change approvals, the work environment, and the work folder.',
            ),
      children: [
        ListTile(
          enabled: !settingUp,
          leading: const Icon(Icons.verified_user_outlined),
          title: Text(tr('승인', 'Approval')),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                approvalLabel(mode),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(approvalDetail(mode)),
            ],
          ),
          trailing: _can('approvalMode') && mode != 'custom'
              ? const Icon(Icons.expand_more)
              : null,
          // Custom holds rules written on the computer, which only it may
          // put on or take off.
          onTap: _can('approvalMode') && mode != 'custom'
              ? () => _pickApproval(current)
              : null,
        ),
        ListTile(
          leading: const Icon(Icons.computer_outlined),
          title: Text(tr('일하는 곳', 'Where it works')),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                placeLabel(place, backend: backend),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(placeLine(place, botName, backend: backend)),
            ],
          ),
        ),
        ListTile(
          enabled: !settingUp,
          leading: const Icon(Icons.folder_outlined),
          title: Text(tr('작업 폴더', 'Work folder')),
          subtitle: Text(
            folder == null
                ? tr(
                    '전용 작업 공간 (컴퓨터 안의 비공개 폴더)',
                    'Its own workspace (a private folder on the computer)',
                  )
                : tr('컴퓨터의 $folder', '$folder on the computer'),
          ),
          trailing: _can('cwd') ? const Icon(Icons.edit_outlined) : null,
          onTap: _can('cwd') ? () => _editFolder(current) : null,
        ),
      ],
    );
  }

  Widget _skills() {
    final list = skills;
    final available = library;
    final switchable = widget.store.abilities.has('botDepth');
    final assigned =
        list?.where((skill) => skill.library).toList() ?? const <Skill>[];
    return FormSection(
      title: tr('스킬', 'Skills'),
      footer: list == null
          ? null
          : switchable
          ? tr(
              '새 스킬은 컴퓨터의 OpenMausBot에서 추가할 수 있어요.',
              'Add new skills in OpenMausBot on the computer.',
            )
          : tr(
              '스킬은 컴퓨터의 OpenMausBot에서 추가하거나 끌 수 있어요.',
              'Add or turn off skills in OpenMausBot on the computer.',
            ),
      children: [
        if (available != null || assigned.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: Text(tr('스킬 라이브러리', 'Skill library')),
            subtitle: Text(
              tr(
                '배정 ${assigned.length}개 · 배정 가능 ${available?.length ?? 0}개',
                '${assigned.length} assigned · ${available?.length ?? 0} available',
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    _SkillLibraryPage(assigned, available ?? const []),
              ),
            ),
          ),
        if (list == null)
          skillsError == null
              ? const Padding(
                  padding: EdgeInsets.all(18),
                  child: Center(child: CircularProgressIndicator()),
                )
              : NoteLine(skillsError!, icon: Icons.info_outline)
        else if (list.isEmpty)
          NoteLine(tr('이 봇에 설치한 스킬이 없어요.', 'No skills installed for this bot.'))
        else
          for (final skill in list)
            ListTile(
              leading: Icon(
                skill.enabled ? Icons.auto_awesome_outlined : Icons.block,
                color: skill.enabled ? moss : Colors.grey,
              ),
              title: Text(skill.name),
              subtitle: skill.description.isEmpty
                  ? null
                  : Text(
                      skill.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: switchable
                  ? Switch(
                      value: skill.enabled,
                      onChanged: _togglingSkills.contains(skill.name)
                          ? null
                          : (on) => _toggleSkill(skill, on),
                    )
                  : skill.library
                  ? Chip(
                      label: Text(tr('라이브러리', 'Library')),
                      visualDensity: VisualDensity.compact,
                    )
                  : skill.enabled
                  ? null
                  : Text(tr('꺼짐', 'Off'), style: quiet),
            ),
      ],
    );
  }
}

class _SkillLibraryPage extends StatelessWidget {
  const _SkillLibraryPage(this.assigned, this.available);

  final List<Skill> assigned;
  final List<Skill> available;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('스킬 라이브러리', 'Skill library'))),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FormSection(
            title: tr('이 봇에 배정됨', 'Assigned to this bot'),
            children: [
              if (assigned.isEmpty)
                NoteLine(
                  tr('배정된 라이브러리 스킬이 없어요.', 'No library skills assigned.'),
                ),
              for (final skill in assigned)
                _row(
                  skill,
                  skill.enabled ? tr('사용 중', 'In use') : tr('꺼짐', 'Off'),
                ),
            ],
          ),
          FormSection(
            title: tr('배정 가능', 'Available'),
            footer: tr(
              '스킬 배정은 연결된 컴퓨터에서 바꿀 수 있어요.',
              'Change skill assignments on the connected computer.',
            ),
            children: [
              if (available.isEmpty)
                NoteLine(
                  tr(
                    '이 봇에 더 배정할 스킬이 없어요.',
                    'No more skills to assign to this bot.',
                  ),
                ),
              for (final skill in available)
                _row(skill, tr('배정 안 됨', 'Not assigned')),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _row(Skill skill, String state) => ListTile(
    leading: const Icon(Icons.description_outlined),
    title: Text(skill.name),
    subtitle: skill.description.isEmpty ? null : Text(skill.description),
    trailing: Text(state),
  );
}

List<Skill> _readSkills(Object? values, {bool offered = false}) {
  if (values is! List) return const [];
  Skill? read(Object? row) {
    if (row is String && row.isNotEmpty) {
      return (name: row, description: '', enabled: !offered, library: offered);
    }
    final data = object(row);
    final name = field(data, 'name');
    if (data == null || name == null || name.isEmpty) return null;
    return (
      name: name,
      description: field(data, 'description') ?? '',
      enabled: !offered && data['enabled'] != false,
      library:
          offered ||
          data['library'] == true ||
          field(data, 'origin') == 'library' ||
          field(data, 'source') == 'library',
    );
  }

  final seen = <String>{};
  return [
    for (final row in values) ?read(row),
  ].where((skill) => seen.add(skill.name)).toList();
}

List<Skill> parseSkills(Json result) => _readSkills(result['skills']);

List<Skill> parseAvailableSkills(Json result, List<Skill> installed) {
  final names = installed.map((skill) => skill.name).toSet();
  return _readSkills(
    result['library'],
    offered: true,
  ).where((skill) => !names.contains(skill.name)).toList();
}
