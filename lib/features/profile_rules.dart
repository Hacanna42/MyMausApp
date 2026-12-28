import 'dart:convert';

import '../app_language.dart';
import '../protocol.dart';
import 'profile_ui.dart' show strings;

/// Profile limits from shared/bot-profile.ts. Name and title count
/// characters; instructions (`soul`) are a UTF-8 byte budget.
const nameLimit = 100;
const titleLimit = 200;
const instructionsLimit = 24000;
const avatarMaxBytes = 10 * 1024 * 1024;

int instructionBytes(String text) => utf8.encode(text).length;

bool fitsOnOneLine(String value) => !value.codeUnits.any(
  (code) =>
      code < 0x20 ||
      (code >= 0x7f && code <= 0x9f) ||
      code == 0x2028 ||
      code == 0x2029,
);

String? nameProblem(String value) {
  final name = value.trim();
  if (name.isEmpty) return tr('이름을 입력해 주세요.', 'Enter a name.');
  if (name.length > nameLimit) {
    return tr(
      '이름은 $nameLimit자까지 쓸 수 있어요.',
      'Names can be up to $nameLimit characters.',
    );
  }
  if (!fitsOnOneLine(name)) {
    return tr('이름은 한 줄로 써 주세요.', 'Keep the name on one line.');
  }
  return null;
}

String? titleProblem(String value) {
  final title = value.trim();
  if (title.length > titleLimit) {
    return tr(
      '라벨은 $titleLimit자까지 쓸 수 있어요.',
      'Labels can be up to $titleLimit characters.',
    );
  }
  if (!fitsOnOneLine(title)) {
    return tr('라벨은 한 줄로 써 주세요.', 'Keep the label on one line.');
  }
  return null;
}

/// The MIME type of a picked avatar, or null when the server would refuse it.
String? avatarMime(String name) =>
    switch (name.toLowerCase().split(RegExp('[./]')).last) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      _ => null,
    };

/// `botAvatarUrlFromStoredPath`: only this computer's own attachments.
String? avatarUrlFromPath(String path) {
  final name = path.replaceAll('\\', '/').split('/').last;
  final url = '/api/attachments/$name';
  return RegExp(
        r'^/api/attachments/[A-Za-z0-9-]+\.(?:png|jpg|gif|webp)$',
      ).hasMatch(url)
      ? url
      : null;
}

const avatarCrops = ['mascot', 'circle', 'rounded', 'square'];

String cropLabel(String crop) => switch (crop) {
  'circle' => tr('원형', 'Circle'),
  'rounded' => tr('둥근 사각형', 'Rounded square'),
  'square' => tr('사각형', 'Square'),
  _ => tr('마스코트', 'Mascot'),
};

// ── Approval ─────────────────────────────────────────────────────────────

const approvalModes = ['ask', 'edits', 'auto', 'full', 'custom'];

/// `approvalModeFor`: unknown values fail closed to the legacy Auto bit.
String approvalModeOf(Json? bot) {
  final mode = field(bot, 'approvalMode');
  if (approvalModes.contains(mode)) return mode!;
  return bot?['autoApprove'] == true ? 'auto' : 'ask';
}

/// The levels a phone may choose for a bot on [driver]. "Allow edits" exists
/// only where the engine has such a mode, and Custom is the computer's own.
List<String> approvalChoices(String? driver, String current) => [
  'ask',
  if (current == 'edits' ||
      const {
        'claudeAgent',
        'grokAgent',
        'antigravityAgent',
        'qwenAgent',
        'geminiAgent',
        'hermesAgent',
      }.contains(driver))
    'edits',
  'auto',
  'full',
];

String approvalLabel(String mode) => switch (mode) {
  'edits' => tr('편집 자동 허용', 'Allow edits'),
  'auto' => tr('자동', 'Auto'),
  'full' => tr('전체 권한', 'Full access'),
  'custom' => tr('사용자 지정', 'Custom'),
  _ => tr('매번 묻기', 'Always ask'),
};

String approvalDetail(String mode) => switch (mode) {
  'edits' => tr(
    '파일 편집은 바로 하고, 그 밖의 작업은 먼저 물어봐요.',
    'Edits files right away and asks first for anything else.',
  ),
  'auto' => tr(
    '엔진의 검토 기능이 안전한 작업은 승인하고 위험한 작업은 막아요.',
    'The engine\'s review approves safe actions and blocks risky ones.',
  ),
  'full' => tr(
    '이 모드에서는 봇이 승인 요청 없이 작업해요. 신뢰하는 봇에만 켜 주세요.',
    'In this mode the bot works without asking for approval. Enable it only for bots you trust.',
  ),
  'custom' => tr(
    '컴퓨터에서 정한 Codex 규칙을 따라요.',
    'Follows the Codex rules set on the computer.',
  ),
  _ => tr('도구를 쓰기 전에 매번 허락을 받아요.', 'Asks you each time before using a tool.'),
};

// ── Where it works ───────────────────────────────────────────────────────

/// "auto", "local", "browser", "vm", "cloud", "off", or a newer value.
String placeOf(Json? bot) => field(bot, 'computer') ?? 'auto';

String placeLabel(String place, {String? backend}) => switch (place) {
  'auto' => tr('자동', 'Auto'),
  'local' => tr('이 컴퓨터', 'This computer'),
  'browser' => tr('브라우저', 'Browser'),
  'vm' => tr('로컬 VM', 'Local VM'),
  'cloud' =>
    backend == 'vps'
        ? tr('내 서버', 'My server')
        : tr('클라우드 컴퓨터', 'Cloud computer'),
  'off' => tr('사용 안 함', 'Off'),
  _ => tr('기타', 'Other'),
};

String placeLine(
  String place,
  String bot, {
  String? backend,
}) => switch (place) {
  'auto' => tr(
    '작업에 맞춰 내장 브라우저, 개인 데스크톱, 컴퓨터 화면 중 하나를 써요.',
    'The bot picks the built-in browser, a private desktop, or your computer screen for each task.',
  ),
  'local' => tr(
    '이 컴퓨터의 화면, 마우스, 키보드를 직접 써요.',
    'Uses this computer\'s screen, mouse, and keyboard directly.',
  ),
  'browser' => tr(
    '내장 브라우저에서 웹 작업을 할 수 있어요. 데스크톱 앱에는 접근할 수 없어요.',
    "The bot can use websites in the built-in browser. It can't access desktop apps.",
  ),
  'vm' => tr(
    '봇이 이 기기에서 내 화면과 분리된 Linux 데스크톱을 써요.',
    'The bot uses a separate Linux desktop on this device.',
  ),
  'cloud' =>
    backend == 'vps'
        ? tr('SSH로 연결한 내 서버에서 일해요.', 'Works on your server over SSH.')
        : tr(
            '$bot 전용 클라우드 컴퓨터를 써요. 작업에 필요할 때 켜져요.',
            'A cloud computer reserved for $bot starts when a task needs it.',
          ),
  'off' => tr(
    '$bot에게 연결된 화면이 없어요. 대화나 화면이 필요 없는 작업은 할 수 있어요.',
    "$bot has no screen. It can chat and run tasks that don't need one.",
  ),
  _ => tr(
    '컴퓨터의 OpenMausBot에서 정한 곳에서 일해요.',
    'Works where OpenMausBot on the computer decides.',
  ),
};

/// `cwd`: absent or blank means the bot's private workspace.
String? folderOf(Json? bot) {
  final cwd = field(bot, 'cwd')?.trim();
  return cwd == null || cwd.isEmpty ? null : cwd;
}

// ── Model ────────────────────────────────────────────────────────────────

typedef ModelChoice = ({String id, String label});

class Engine {
  const Engine({
    required this.id,
    required this.driver,
    required this.name,
    required this.available,
    required this.defaultModel,
    required this.options,
    required this.effortLevels,
  });
  final String id;
  final String driver;
  final String name;
  final bool available;
  final String defaultModel;
  final List<ModelChoice> options;
  final List<String> effortLevels;

  String get label =>
      available ? name : tr('$name (사용 불가)', '$name (unavailable)');

  bool offers(String model) =>
      model == defaultModel || options.any((option) => option.id == model);

  static Engine? read(Json row) {
    final id = field(row, 'instanceId');
    if (id == null || id.isEmpty) return null;
    final models = object(row['models']);
    final name = field(row, 'displayName')?.trim();
    return Engine(
      id: id,
      driver: field(row, 'driverKind') ?? '',
      name: name == null || name.isEmpty ? id : name,
      available: field(object(row['snapshot']), 'state') == 'available',
      defaultModel: field(models, 'default') ?? '',
      options: [
        for (final option in objects(models?['options']))
          if (field(option, 'id') case final id? when id.isNotEmpty)
            (id: id, label: field(option, 'label') ?? id),
      ],
      effortLevels: strings(
        object(row['capabilities'])?['effortLevels'],
      ).where((level) => level.isNotEmpty).toSet().toList(),
    );
  }
}

List<Engine> parseEngines(Json result) =>
    objects(result['instances']).map(Engine.read).nonNulls.toList();

/// A model selection as the wire carries it: an absent effort is the engine
/// default, never `null`.
typedef Selection = ({String instanceId, String model, String? effort});

Selection selectionOf(Json? bot) {
  final saved = object(bot?['modelSelection']);
  return (
    instanceId: field(saved, 'instanceId') ?? '',
    model: field(saved, 'model') ?? '',
    effort: field(saved, 'effort'),
  );
}

Json selectionJson(Selection selection) => {
  'instanceId': selection.instanceId,
  'model': selection.model,
  'effort': ?selection.effort,
};

/// Available engines, with the saved one in front when it has gone away.
List<Engine> engineChoices(List<Engine> engines, Selection saved) {
  final available = engines.where((engine) => engine.available).toList();
  final current = engines
      .where((engine) => engine.id == saved.instanceId)
      .firstOrNull;
  return current != null && !current.available
      ? [current, ...available]
      : available;
}

/// The engine's default first, then its options, then the current model if
/// the catalog no longer lists it — each id once.
List<ModelChoice> modelChoices(Engine? engine, String selected) {
  final seen = <String>{};
  final out = <ModelChoice>[];
  if (engine != null) {
    final fallback = engine.defaultModel;
    if (fallback.isNotEmpty && seen.add(fallback)) {
      out.add((
        id: fallback,
        label:
            engine.options.where((o) => o.id == fallback).firstOrNull?.label ??
            fallback,
      ));
    }
    for (final option in engine.options) {
      if (seen.add(option.id)) out.add(option);
    }
  }
  if (selected.isNotEmpty && seen.add(selected)) {
    out.add((id: selected, label: selected));
  }
  return out;
}

/// Choosing an engine: back on the saved one restores its model and effort,
/// any other starts on its default model with the engine-default effort.
Selection engineDefaults(Engine engine, Selection saved) =>
    engine.id == saved.instanceId
    ? (
        instanceId: engine.id,
        model: saved.model,
        effort: engine.effortLevels.contains(saved.effort)
            ? saved.effort
            : null,
      )
    : (instanceId: engine.id, model: engine.defaultModel, effort: null);

bool canApplyModel({
  required bool loaded,
  required bool busy,
  required Engine? engine,
  required Selection draft,
  required Selection saved,
}) {
  if (!loaded || busy || engine == null || !engine.available) return false;
  final effortOk =
      draft.effort == null || engine.effortLevels.contains(draft.effort);
  return engine.offers(draft.model) && effortOk && draft != saved;
}

/// Why "apply" is off, or null when nothing stands in the way.
String? modelNote({required bool busy, required Engine? engine}) {
  if (busy) {
    return tr(
      '모델을 바꾸려면 진행 중인 작업이 끝나기를 기다리거나 작업을 멈춰 주세요.',
      'Wait for the task to finish or stop it before changing models.',
    );
  }
  if (engine != null && !engine.available) {
    return tr(
      '사용할 수 있는 엔진을 골라야 모델을 바꿀 수 있어요.',
      'Pick an available engine to change the model.',
    );
  }
  return null;
}

String effortLabel(String? effort) => switch (effort?.toLowerCase()) {
  null => tr('자동', 'Auto'),
  'none' => tr('생각 안 함', 'No thinking'),
  'minimal' => tr('최소', 'Minimal'),
  'low' => tr('낮음', 'Low'),
  'medium' => tr('보통', 'Medium'),
  'high' => tr('높음', 'High'),
  'xhigh' => tr('매우 높음', 'Extra high'),
  'max' => tr('최대', 'Max'),
  'ultra' => tr('울트라', 'Ultra'),
  'persistent' => tr('지속', 'Persistent'),
  final other => other,
};

/// Whether a bot or its selected thread is working right now.
bool botBusy(Json? bot) =>
    bot?['busy'] == true ||
    objects(bot?['tasks']).any((task) => task['busy'] == true);
