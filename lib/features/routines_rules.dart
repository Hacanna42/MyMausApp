import '../app_language.dart';
import '../protocol.dart';
import '../workspace.dart';

/// Routine decisions without widgets: schedule labels, the cron calculator,
/// the editor's schedule draft, run statuses and the calendar projection.
/// Ported from shared/routines.ts, routine-schedule.ts, cron-label.ts and the
/// OpenMausBot Android app's RoutineRules / RoutineCalendar.

List<String> get weekdayNames => [
  tr('일', 'Sun'),
  tr('월', 'Mon'),
  tr('화', 'Tue'),
  tr('수', 'Wed'),
  tr('목', 'Thu'),
  tr('금', 'Fri'),
  tr('토', 'Sat'),
];
const _weekdaysLong = [
  'Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', //
  'Saturday',
];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];
const _monthsLong = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];
const nameLimit = 80;
const promptLimit = 20000;
const legacyDurationMinutes = 30;
final timeoutOptions = [for (var m = 5; m <= 240; m += 5) m];
const intervalPresets = [5, 10, 15, 30, 60];
const pushLineLimit = 100;
const defaultIntervalTimeout = 30;
const activeStatuses = {'queued', 'running', 'waiting'};

int? millis(Object? value) =>
    value is num && value.isFinite ? value.toInt() : null;

DateTime? instant(Object? value) => switch (millis(value)) {
  final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
  null => null,
};

String _two(int value) => value.toString().padLeft(2, '0');

/// "1 hour", "2 hours": English counts with the right plural.
String _count(int value, String unit) => '$value $unit${value == 1 ? '' : 's'}';

/// 1st, 2nd, 3rd, 4th … 11th, 12th, 13th … 21st.
String ordinal(int value) {
  final tens = value % 100;
  final suffix = tens >= 11 && tens <= 13
      ? 'th'
      : switch (value % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$value$suffix';
}

String _twelveHour(int hour, int minute) =>
    '${hour % 12 == 0 ? 12 : hour % 12}:${_two(minute)} ${hour < 12 ? 'AM' : 'PM'}';

/// An "HH:MM" wall time as English reads it ("9:00 AM"); anything else as is.
String _wallText(String? text) {
  final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(text ?? '');
  if (match == null) return text ?? '--:--';
  final hour = int.parse(match[1]!);
  final minute = int.parse(match[2]!);
  return hour > 23 || minute > 59 ? text! : _twelveHour(hour, minute);
}

/// "09:00" in Korean, "9:00 AM" in English.
String timeText(int hour, int minute) =>
    tr('${_two(hour)}:${_two(minute)}', _twelveHour(hour, minute));

String clockText(DateTime at) => timeText(at.hour, at.minute);

/// "11월 28일" / "Nov 28".
String monthDayText(DateTime at) =>
    tr('${at.month}월 ${at.day}일', '${_months[at.month - 1]} ${at.day}');

/// "2026년 11월" / "November 2026".
String monthYearText(DateTime at) =>
    tr('${at.year}년 ${at.month}월', '${_monthsLong[at.month - 1]} ${at.year}');

int _dayDiff(DateTime a, DateTime b) => DateTime.utc(
  a.year,
  a.month,
  a.day,
).difference(DateTime.utc(b.year, b.month, b.day)).inDays;

/// Whether [at] is today, tomorrow or yesterday, i.e. [dayText] says so in
/// a word instead of a date.
bool isNearDay(DateTime at, {DateTime? now}) =>
    _dayDiff(at, now ?? DateTime.now()).abs() <= 1;

/// 오늘 / 내일 / 어제, otherwise "11월 28일 (토)" with the year when it differs.
String dayText(DateTime at, {DateTime? now}) {
  now ??= DateTime.now();
  final diff = _dayDiff(at, now);
  if (diff == 0) return tr('오늘', 'Today');
  if (diff == 1) return tr('내일', 'Tomorrow');
  if (diff == -1) return tr('어제', 'Yesterday');
  final weekday = weekdayNames[at.weekday % 7];
  final date = tr(
    '${at.month}월 ${at.day}일 ($weekday)',
    '$weekday, ${_months[at.month - 1]} ${at.day}',
  );
  return at.year == now.year
      ? date
      : tr('${at.year}년 $date', '$date, ${at.year}');
}

String stampText(DateTime at, {DateTime? now}) => tr(
  '${dayText(at, now: now)} ${clockText(at)}',
  '${dayText(at, now: now)} at ${clockText(at)}',
);

String durationText(Duration value) {
  final seconds = value.inSeconds;
  if (seconds < 60) {
    return tr(
      '${seconds < 1 ? 1 : seconds}초',
      '${seconds < 1 ? 1 : seconds} sec',
    );
  }
  final minutes = value.inMinutes;
  if (minutes < 60) return tr('$minutes분', '$minutes min');
  final hours = value.inHours;
  if (hours < 24) {
    final rest = minutes % 60;
    return rest == 0
        ? tr('$hours시간', '$hours hr')
        : tr('$hours시간 $rest분', '$hours hr $rest min');
  }
  final rest = hours % 24;
  return rest == 0
      ? tr('${value.inDays}일', _count(value.inDays, 'day'))
      : tr(
          '${value.inDays}일 $rest시간',
          '${_count(value.inDays, 'day')} $rest hr',
        );
}

List<int> weekdaysOf(Object? value) => value is List
    ? ({
        for (final day in value.whereType<num>()) day.toInt(),
      }..removeWhere((day) => day < 0 || day > 6)).toList()
    : [];

/// Monday-first, the way a Korean week is read.
List<int> mondayFirst(Iterable<int> days) =>
    days.toSet().toList()..sort((a, b) => (a + 6) % 7 - (b + 6) % 7);

String daysLabel(Iterable<int> days, {bool weekly = true}) {
  final set = days.toSet();
  if (set.length == 7) return tr('매일', 'Every day');
  if (set.length == 5 && set.containsAll(const [1, 2, 3, 4, 5])) {
    return tr('평일', 'Weekdays');
  }
  if (set.length == 2 && set.containsAll(const [0, 6])) {
    return tr('주말', 'Weekends');
  }
  if (set.isEmpty) return tr('요일 없음', 'No days');
  final names = mondayFirst(
    set,
  ).map((day) => weekdayNames[day]).join(tr('·', ', '));
  return weekly ? tr('매주 $names', 'Every $names') : names;
}

String everyLabel(int minutes) {
  if (minutes < 60) {
    return tr(
      '$minutes분마다',
      minutes == 1 ? 'Every minute' : 'Every $minutes minutes',
    );
  }
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0
      ? tr(
          '${minutes ~/ 60}시간마다',
          hours == 1 ? 'Every hour' : 'Every $hours hours',
        )
      : tr(
          '${minutes ~/ 60}시간 $rest분마다',
          'Every ${_count(hours, 'hour')} ${_count(rest, 'minute')}',
        );
}

/// The routine's one-line schedule, in Korean.
String scheduleLabel(Json? schedule, {DateTime? now, String? localZone}) {
  switch (field(schedule, 'type')) {
    case 'once':
      final at = instant(schedule!['at']);
      return at == null
          ? tr('한 번 · 날짜 정보 없음', 'Once · No date')
          : tr(
              '한 번 · ${stampText(at, now: now)}',
              'Once · ${stampText(at, now: now)}',
            );
    case 'daily':
      final days = weekdaysOf(schedule!['weekdays']);
      return tr(
        '${daysLabel(days)} ${field(schedule, 'time') ?? '--:--'}',
        '${daysLabel(days)} at ${_wallText(field(schedule, 'time'))}',
      );
    case 'interval':
      final every = millis(schedule!['everyMinutes']);
      if (every == null) return tr('반복 간격 정보 없음', 'No repeat interval');
      final parts = [everyLabel(every)];
      if (schedule['weekdays'] is List) {
        final days = weekdaysOf(schedule['weekdays']);
        if (days.length != 7) parts.add(daysLabel(days, weekly: false));
      }
      if (object(schedule['window']) case final window?) {
        parts.add(
          tr(
            '${field(window, 'start') ?? '--:--'}–${field(window, 'end') ?? '--:--'}',
            '${_wallText(field(window, 'start'))}–${_wallText(field(window, 'end'))}',
          ),
        );
      }
      if (instant(schedule['endsAt']) case final ends?) {
        parts.add(
          tr(
            '${stampText(ends, now: now)}까지',
            'Until ${stampText(ends, now: now)}',
          ),
        );
      }
      return parts.join(' · ');
    case 'cron':
      return cronLabel(
        field(schedule, 'expression') ?? '',
        field(schedule, 'timeZone') ?? '',
        localZone: localZone,
      );
    default:
      return tr('새 버전의 일정', 'Schedule from a newer version');
  }
}

/// Port of cron-label.ts: familiar presets read as words, anything else keeps
/// its exact expression. Presentation only, never a second source of truth.
String cronLabel(String expression, String timeZone, {String? localZone}) {
  final parts = expression.trim().split(RegExp(r'\s+'));
  String at(int index) => index < parts.length ? parts[index] : '';
  final [minute, hour, day, month, weekday] = [
    for (var i = 0; i < 5; i++) at(i),
  ];
  final digits = RegExp(r'^\d+$');
  var label = tr('크론 $expression', 'Cron $expression');
  if (digits.hasMatch(minute) && digits.hasMatch(hour)) {
    final clock = '${hour.padLeft(2, '0')}:${minute.padLeft(2, '0')}';
    final time = tr(clock, _wallText(clock));
    final monthDay = digits.hasMatch(day) ? int.parse(day) : null;
    if (weekday == '*' && month == '*') {
      if (day == '*') {
        label = tr('매일 $time', 'Every day at $time');
      } else if (day == 'L') {
        label = tr('매월 마지막 날 $time', 'Last day of every month at $time');
      } else if (monthDay != null) {
        label = tr(
          '매월 $monthDay일 $time',
          '${ordinal(monthDay)} of every month at $time',
        );
      }
    } else if (weekday == '*' && digits.hasMatch(month) && monthDay != null) {
      final number = int.parse(month);
      if (number >= 1 && number <= 12) {
        label = tr(
          '매년 $number월 $monthDay일 $time',
          'Every year on ${_months[number - 1]} $monthDay at $time',
        );
      }
    } else if (day == '*' && month == '*') {
      if (weekday == '1-5' || weekday.toUpperCase() == 'MON-FRI') {
        label = tr('평일 $time', 'Weekdays at $time');
      } else if (RegExp(r'^[0-7]$').hasMatch(weekday)) {
        final index = int.parse(weekday) % 7;
        label = tr(
          '매주 ${weekdayNames[index]}요일 $time',
          'Every ${_weekdaysLong[index]} at $time',
        );
      } else if (RegExp(
            r'^([0-7])#([1-5]|L)$',
            caseSensitive: false,
          ).firstMatch(weekday)
          case final nth?) {
        final order = nth[2]!.toUpperCase() == 'L'
            ? tr('마지막', 'Last')
            : [
                tr('첫째', 'First'),
                tr('둘째', 'Second'),
                tr('셋째', 'Third'),
                tr('넷째', 'Fourth'),
                tr('다섯째', 'Fifth'),
              ][int.parse(nth[2]!) - 1];
        final index = int.parse(nth[1]!) % 7;
        label = tr(
          '매월 $order 주 ${weekdayNames[index]}요일 $time',
          '$order ${_weekdaysLong[index]} of every month at $time',
        );
      }
    }
  }
  final zone = timeZone.trim();
  return zone.isEmpty || zone == localZone ? label : '$label · $zone';
}

/// A five-field cron date calculator with croner's semantics: names, ranges,
/// steps and lists; `L`, `LW` and `nW` in day-of-month; `n#k` and `nL` in
/// weekday; and OR matching when both day fields are restricted.
class CronSchedule {
  CronSchedule._(
    this.minutes,
    this.hours,
    this._days,
    this._months,
    this._weekdays,
    this._nth,
    this._lastDay,
    this._lastWorkday,
    this._nearest,
    this._anyDay,
    this._anyWeekday,
  );

  final List<int> minutes;
  final List<int> hours;
  final Set<int> _days;
  final Set<int> _months;
  final Set<int> _weekdays;
  final List<(int, int)> _nth;
  final bool _lastDay;
  final bool _lastWorkday;
  final Set<int> _nearest;
  final bool _anyDay;
  final bool _anyWeekday;

  static const _monthNames = {
    'JAN': 1, 'FEB': 2, 'MAR': 3, 'APR': 4, 'MAY': 5, 'JUN': 6, //
    'JUL': 7, 'AUG': 8, 'SEP': 9, 'OCT': 10, 'NOV': 11, 'DEC': 12,
  };
  static const _dayNames = {
    'SUN': 0, 'MON': 1, 'TUE': 2, 'WED': 3, 'THU': 4, 'FRI': 5, 'SAT': 6, //
  };

  /// Whitespace-collapsed expression, or a Korean [FormatException].
  static String normalize(String input) {
    final expression = input.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (expression.length > 256 ||
        expression.split(' ').length != 5 ||
        expression.contains('@')) {
      throw FormatException(
        tr(
          '크론 식은 "분 시 일 월 요일" 다섯 칸으로 입력해 주세요.',
          'Enter a cron expression with five fields: "minute hour day month weekday".',
        ),
      );
    }
    return expression;
  }

  static CronSchedule parse(String input) {
    final fields = normalize(input).split(' ');
    final days = <int>{};
    final nearest = <int>{};
    var lastDay = false;
    var lastWorkday = false;
    for (final part in fields[2].split(',')) {
      final upper = part.toUpperCase();
      if (upper == 'L') {
        lastDay = true;
      } else if (upper == 'LW') {
        lastWorkday = true;
      } else if (RegExp(r'^(\d{1,2})W$').firstMatch(upper) case final m?) {
        nearest.add(_value(m[1]!, 1, 31, tr('일', 'day'), const {}));
      } else {
        days.addAll(_values(part, 1, 31, tr('일', 'day'), const {}));
      }
    }
    final weekdays = <int>{};
    final nth = <(int, int)>[];
    for (final part in fields[4].split(',')) {
      final upper = part.toUpperCase();
      if (RegExp(r'^(\w+)#([1-5]|L)$').firstMatch(upper) case final m?) {
        nth.add((
          _value(m[1]!, 0, 7, tr('요일', 'weekday'), _dayNames) % 7,
          m[2] == 'L' ? -1 : int.parse(m[2]!),
        ));
      } else if (RegExp(r'^(\w+)L$').firstMatch(upper) case final m?) {
        nth.add((_value(m[1]!, 0, 7, tr('요일', 'weekday'), _dayNames) % 7, -1));
      } else {
        weekdays.addAll(
          _values(
            part,
            0,
            7,
            tr('요일', 'weekday'),
            _dayNames,
          ).map((day) => day % 7),
        );
      }
    }
    bool any(String text) => text == '*' || text == '?';
    return CronSchedule._(
      _values(fields[0], 0, 59, tr('분', 'minute'), const {}).toList()..sort(),
      _values(fields[1], 0, 23, tr('시', 'hour'), const {}).toList()..sort(),
      days,
      _values(fields[3], 1, 12, tr('월', 'month'), _monthNames).toSet(),
      weekdays,
      nth,
      lastDay,
      lastWorkday,
      nearest,
      any(fields[2]),
      any(fields[4]),
    );
  }

  static Never _invalid(String name) => throw FormatException(
    tr(
      '크론 식의 $name 칸을 확인해 주세요.',
      'Check the $name field of the cron expression.',
    ),
  );

  static int _value(String text, int min, int max, String name, Map names) {
    final upper = text.toUpperCase();
    final value =
        names[upper] as int? ??
        (RegExp(r'^\d{1,2}$').hasMatch(text) ? int.parse(text) : null);
    if (value == null || value < min || value > max) _invalid(name);
    return value;
  }

  static Iterable<int> _values(
    String text,
    int min,
    int max,
    String name,
    Map<String, int> names,
  ) sync* {
    for (final part in text.split(',')) {
      final pieces = part.split('/');
      if (part.isEmpty || pieces.length > 2) _invalid(name);
      var step = 1;
      if (pieces.length == 2) {
        step = int.tryParse(pieces[1]) ?? 0;
        if (step < 1 || !RegExp(r'^\d+$').hasMatch(pieces[1])) _invalid(name);
      }
      final range = pieces[0];
      int low;
      int high;
      if (range == '*' || range == '?') {
        low = min;
        high = max;
      } else if (range.contains('-')) {
        final ends = range.split('-');
        if (ends.length != 2) _invalid(name);
        low = _value(ends[0], min, max, name, names);
        high = _value(ends[1], min, max, name, names);
        if (low > high) _invalid(name);
      } else {
        low = _value(range, min, max, name, names);
        high = pieces.length == 2 ? max : low;
      }
      for (var value = low; value <= high; value += step) {
        yield value;
      }
    }
  }

  static int _workday(int year, int month, int day, int last) {
    final weekday = DateTime.utc(year, month, day).weekday % 7;
    if (weekday == 6) return day > 1 ? day - 1 : day + 2;
    if (weekday == 0) return day < last ? day + 1 : day - 2;
    return day;
  }

  bool matchesDay(int year, int month, int day) {
    if (!_months.contains(month)) return false;
    final last = DateTime.utc(year, month + 1, 0).day;
    if (day > last) return false;
    final weekday = DateTime.utc(year, month, day).weekday % 7;
    bool dayMatch() =>
        _days.contains(day) ||
        (_lastDay && day == last) ||
        (_lastWorkday && day == _workday(year, month, last, last)) ||
        _nearest.any(
          (n) => _workday(year, month, n.clamp(1, last), last) == day,
        );
    bool weekdayMatch() =>
        _weekdays.contains(weekday) ||
        _nth.any(
          (rule) =>
              rule.$1 == weekday &&
              (rule.$2 == -1 ? day + 7 > last : (day - 1) ~/ 7 + 1 == rule.$2),
        );
    if (_anyDay && _anyWeekday) return true;
    if (_anyDay) return weekdayMatch();
    if (_anyWeekday) return dayMatch();
    return dayMatch() || weekdayMatch();
  }

  /// The first run strictly after [after], in [after]'s own clock (local or
  /// UTC), within 30 years and not past the year 3000.
  DateTime? next(DateTime after) {
    final utc = after.isUtc;
    for (var offset = 0; offset <= 366 * 30; offset++) {
      final day = utc
          ? DateTime.utc(after.year, after.month, after.day + offset)
          : DateTime(after.year, after.month, after.day + offset);
      if (day.year > 3000) return null;
      if (!matchesDay(day.year, day.month, day.day)) continue;
      for (final hour in hours) {
        for (final minute in minutes) {
          final at = utc
              ? DateTime.utc(day.year, day.month, day.day, hour, minute)
              : DateTime(day.year, day.month, day.day, hour, minute);
          if (at.isAfter(after)) return at;
        }
      }
    }
    return null;
  }

  List<DateTime> nextRuns(DateTime after, int count) {
    final runs = <DateTime>[];
    var cursor = after;
    while (runs.length < count) {
      final at = next(cursor);
      if (at == null) break;
      runs.add(at);
      cursor = at;
    }
    return runs;
  }
}

final _zonePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_+-]*(?:/[A-Za-z0-9_+-]+)+$');

/// Port of normalizeCronSchedule: a whitespace-normalised `{type: cron}`
/// schedule, or a Korean [FormatException].
Json normalizeCron(String expression, String timeZone, {DateTime? now}) {
  final normalized = CronSchedule.normalize(expression);
  final cron = CronSchedule.parse(normalized);
  final zone = timeZone.trim();
  if (zone.length > 128 || !(zone == 'UTC' || _zonePattern.hasMatch(zone))) {
    throw FormatException(
      tr(
        '시간대는 Asia/Seoul, UTC처럼 IANA 이름으로 입력해 주세요.',
        'Enter the time zone as an IANA name, like America/New_York or UTC.',
      ),
    );
  }
  if (cron.next((now ?? DateTime.now()).toUtc()) == null) {
    throw FormatException(
      tr(
        '앞으로 실행될 날짜가 없는 일정이에요. 실제로 있는 날짜를 골라 주세요.',
        "This schedule has no future dates. Pick a date that exists.",
      ),
    );
  }
  return {'type': 'cron', 'expression': normalized, 'timeZone': zone};
}

/// The phone's IANA zone, guessed from its abbreviation and offset because
/// Dart exposes no zone id. Editable wherever it is used.
String localTimeZone([DateTime? now]) {
  now ??= DateTime.now();
  final name = now.timeZoneName;
  final offset = now.timeZoneOffset.inMinutes;
  if (_zonePattern.hasMatch(name) || name == 'UTC') return name;
  const byName = {
    'KST': 'Asia/Seoul', 'JST': 'Asia/Tokyo', 'IST': 'Asia/Kolkata', //
    'SGT': 'Asia/Singapore', 'HKT': 'Asia/Hong_Kong', 'BST': 'Europe/London',
    'CET': 'Europe/Berlin', 'CEST': 'Europe/Berlin', 'EST': 'America/New_York',
    'EDT': 'America/New_York', 'MST': 'America/Denver', 'MDT': 'America/Denver',
    'PST': 'America/Los_Angeles', 'PDT': 'America/Los_Angeles',
    'AEST': 'Australia/Sydney', 'AEDT': 'Australia/Sydney',
  };
  if (name == 'CST' || name == 'CDT') {
    return offset == 480 ? 'Asia/Shanghai' : 'America/Chicago';
  }
  if (byName[name] case final zone?) return zone;
  const byOffset = {
    540: 'Asia/Seoul', 480: 'Asia/Shanghai', 420: 'Asia/Bangkok', //
    330: 'Asia/Kolkata', 240: 'Asia/Dubai', 180: 'Europe/Moscow',
    120: 'Europe/Athens', 60: 'Europe/Berlin', -300: 'America/New_York',
    -360: 'America/Chicago', -420: 'America/Denver',
    -480: 'America/Los_Angeles', 600: 'Australia/Brisbane',
  };
  return byOffset[offset] ?? 'UTC';
}

enum ScheduleKind {
  once,
  daily,
  weekdays,
  weekly,
  monthly,
  interval,
  cron,
  unknown,
}

Map<ScheduleKind, String> get scheduleKindLabels => {
  ScheduleKind.once: tr('한 번', 'Once'),
  ScheduleKind.daily: tr('매일', 'Every day'),
  ScheduleKind.weekdays: tr('평일', 'Weekdays'),
  ScheduleKind.weekly: tr('매주', 'Weekly'),
  ScheduleKind.monthly: tr('매월', 'Monthly'),
  ScheduleKind.interval: tr('반복 간격', 'Interval'),
  ScheduleKind.cron: tr('크론 직접 입력', 'Custom cron'),
};

/// The editor's schedule while it is being chosen.
class ScheduleDraft {
  ScheduleDraft({
    required this.kind,
    required this.onceAt,
    required this.hour,
    required this.minute,
    required this.days,
    required this.monthDay,
    required this.everyMinutes,
    required this.anchor,
    required this.cron,
    required this.timeZone,
    this.original,
  });

  factory ScheduleDraft.from(Json? schedule, {DateTime? now, String? zone}) {
    now ??= DateTime.now();
    final local = zone ?? localTimeZone(now);
    final time = RegExp(
      r'^(\d{1,2}):(\d{2})$',
    ).firstMatch(field(schedule, 'time') ?? '');
    var hour = time == null ? 9 : int.parse(time[1]!);
    var minute = time == null ? 0 : int.parse(time[2]!);
    if (hour > 23 || minute > 59) (hour, minute) = (9, 0);
    final every = millis(schedule?['everyMinutes']);
    final draft = ScheduleDraft(
      kind: ScheduleKind.daily,
      onceAt:
          instant(schedule?['at']) ??
          DateTime(now.year, now.month, now.day, now.hour + 1),
      hour: hour,
      minute: minute,
      days: weekdaysOf(schedule?['weekdays']).toSet(),
      monthDay: 1,
      everyMinutes: every ?? 15,
      anchor:
          instant(schedule?['anchorAt']) ??
          now.add(Duration(minutes: every ?? 15)),
      cron: field(schedule, 'expression') ?? '0 9 * * *',
      timeZone: field(schedule, 'timeZone') ?? local,
      original: schedule,
    );
    switch (field(schedule, 'type')) {
      case null:
        draft.kind = ScheduleKind.weekdays;
      case 'once':
        draft.kind = ScheduleKind.once;
      case 'daily':
        final days = draft.days;
        draft.kind = days.length == 7
            ? ScheduleKind.daily
            : days.length == 5 && days.containsAll(const [1, 2, 3, 4, 5])
            ? ScheduleKind.weekdays
            : ScheduleKind.weekly;
      case 'interval':
        draft.kind = ScheduleKind.interval;
      case 'cron':
        final monthly = RegExp(
          r'^(\d{1,2}) (\d{1,2}) (\d{1,2}|L) \* \*$',
        ).firstMatch(draft.cron.trim().replaceAll(RegExp(r'\s+'), ' '));
        final m = int.tryParse(monthly?[1] ?? '') ?? 99;
        final h = int.tryParse(monthly?[2] ?? '') ?? 99;
        final d = monthly?[3] == 'L' ? 0 : int.tryParse(monthly?[3] ?? '');
        if (m < 60 && h < 24 && d != null && d <= 31) {
          draft
            ..kind = ScheduleKind.monthly
            ..minute = m
            ..hour = h
            ..monthDay = d;
        } else {
          draft.kind = ScheduleKind.cron;
        }
      default:
        draft.kind = ScheduleKind.unknown;
    }
    if (draft.days.isEmpty) draft.days = {1, 2, 3, 4, 5};
    return draft;
  }

  ScheduleKind kind;
  DateTime onceAt;
  int hour;
  int minute;
  Set<int> days;

  /// 1–31, or 0 for the last day of the month.
  int monthDay;

  /// Null while a custom interval is not a number yet.
  int? everyMinutes;
  DateTime anchor;
  String cron;
  String timeZone;
  final Json? original;

  String get time => '${_two(hour)}:${_two(minute)}';
  String get monthlyExpression =>
      '$minute $hour ${monthDay == 0 ? 'L' : monthDay} * *';

  /// What is wrong with the draft, in Korean, or null when it can be saved.
  String? problem({DateTime? now}) {
    now ??= DateTime.now();
    switch (kind) {
      case ScheduleKind.unknown:
        return tr(
          '새 버전의 OpenMausBot에서 만든 일정이에요. 저장하려면 다른 일정 방식을 골라 주세요.',
          'This schedule was made in a newer version of OpenMausBot. To save, pick a different schedule type.',
        );
      case ScheduleKind.once:
        final unchanged =
            millis(original?['at']) == onceAt.millisecondsSinceEpoch;
        if (!onceAt.isAfter(now) && !unchanged) {
          return tr('지금 이후의 시간을 골라 주세요.', 'Pick a time in the future.');
        }
      case ScheduleKind.weekly:
        if (days.isEmpty) {
          return tr('요일을 하나 이상 골라 주세요.', 'Pick at least one day.');
        }
      case ScheduleKind.interval:
        final every = everyMinutes;
        if (every == null || every < 5 || every > 1440) {
          return tr(
            '반복 간격은 5분에서 1440분(24시간)까지 설정할 수 있어요.',
            'Set a repeat interval from 5 minutes to 1440 minutes (24 hours).',
          );
        }
      case ScheduleKind.monthly || ScheduleKind.cron:
        try {
          normalizeCron(
            kind == ScheduleKind.cron ? cron : monthlyExpression,
            timeZone,
            now: now,
          );
        } on FormatException catch (failure) {
          return failure.message;
        }
      case ScheduleKind.daily || ScheduleKind.weekdays:
        break;
    }
    return null;
  }

  Json toJson() => switch (kind) {
    ScheduleKind.once => {'type': 'once', 'at': onceAt.millisecondsSinceEpoch},
    ScheduleKind.daily => {
      'type': 'daily',
      'time': time,
      'weekdays': [0, 1, 2, 3, 4, 5, 6],
    },
    ScheduleKind.weekdays => {
      'type': 'daily',
      'time': time,
      'weekdays': [1, 2, 3, 4, 5],
    },
    ScheduleKind.weekly => {
      'type': 'daily',
      'time': time,
      'weekdays': days.toList()..sort(),
    },
    ScheduleKind.interval => {
      'type': 'interval',
      'everyMinutes': everyMinutes ?? 15,
      'anchorAt': anchor.millisecondsSinceEpoch,
    },
    ScheduleKind.monthly => normalizeCron(monthlyExpression, timeZone),
    ScheduleKind.cron => normalizeCron(cron, timeZone),
    ScheduleKind.unknown => {...?original},
  };
}

/// The request body for POST /api/routines or PATCH /api/routines/:id.
/// A cleared timeout is sent as an explicit null only on updates.
Json routineBody({
  required String name,
  required String prompt,
  required String botId,
  required String runOn,
  required Json schedule,
  required bool creating,
  int durationMinutes = legacyDurationMinutes,
  int? timeoutMinutes,
  Json extra = const {},
}) {
  final trimmedName = name.trim();
  final trimmedPrompt = prompt.trim();
  return {
    'name': trimmedName.length > nameLimit
        ? trimmedName.substring(0, nameLimit)
        : trimmedName,
    'prompt': trimmedPrompt.length > promptLimit
        ? trimmedPrompt.substring(0, promptLimit)
        : trimmedPrompt,
    'botId': botId,
    'runOn': runOn,
    'schedule': schedule,
    'durationMinutes': durationMinutes,
    if (timeoutMinutes != null || !creating) 'timeoutMinutes': timeoutMinutes,
    ...extra,
  };
}

/// What happens to a run without a limit of its own: the computer's [limits]
/// end it, or on an older one nothing does.
String noLimitText(Json? limits, {bool room = false}) {
  final minutes = millis(limits?[room ? 'goalMinutes' : 'runMinutes']);
  if (minutes == null) return tr('제한 없음', 'No limit');
  final span = durationText(Duration(minutes: minutes));
  return tr('기본 ($span)', 'Default ($span)');
}

/// Whether pause/resume means anything: a one-time routine that already ran
/// has nothing to resume.
bool canToggle(Json routine, {DateTime? now}) {
  final schedule = object(routine['schedule']);
  return switch (field(schedule, 'type')) {
    'daily' || 'cron' => true,
    'interval' =>
      (millis(schedule!['everyMinutes']) ?? 0) >= 5 &&
          (millis(schedule['everyMinutes']) ?? 0) <= 1440 &&
          millis(schedule['anchorAt']) != null,
    'once' =>
      (millis(schedule!['at']) ?? 0) >
          (now ?? DateTime.now()).millisecondsSinceEpoch,
    _ => false,
  };
}

String statusLabel(String? status) => switch (status) {
  'queued' => tr('대기 중', 'Queued'),
  'running' => tr('실행 중', 'Running'),
  'waiting' => tr('응답 필요', 'Your turn'),
  'completed' => tr('완료', 'Done'),
  'failed' => tr('실패', 'Failed'),
  'cancelled' => tr('취소됨', 'Canceled'),
  'missed' => tr('놓침', 'Missed'),
  _ => tr('예정', 'Scheduled'),
};

String triggerLabel(Json run) => switch (field(run, 'triggerSource')) {
  'webhook' => tr('외부 연결로 실행', 'Webhook run'),
  'manual' => tr('직접 실행', 'Manual run'),
  'schedule' => tr('예약 실행', 'Scheduled run'),
  _ =>
    run['manual'] == true
        ? tr('직접 실행', 'Manual run')
        : tr('예약 실행', 'Scheduled run'),
};

int _when(Json run) =>
    millis(run['scheduledFor']) ?? millis(run['createdAt']) ?? 0;

List<Json> newestFirst(Iterable<Json> runs) =>
    runs.toList()..sort((a, b) => _when(b).compareTo(_when(a)));

/// Soonest next run first; routines with none sort last, then by name.
List<Json> soonestFirst(Iterable<Json> routines) =>
    routines.toList()..sort((a, b) {
      final x = millis(a['nextRunAt']);
      final y = millis(b['nextRunAt']);
      if (x != y) {
        if (x == null) return 1;
        if (y == null) return -1;
        return x.compareTo(y);
      }
      return (field(a, 'name') ?? '').compareTo(field(b, 'name') ?? '');
    });

/// What the routine is doing now: an active run wins (waiting on you first),
/// otherwise the newest run's outcome; null when it has never run.
String? routineStatus(String routineId, List<Json> runs) {
  final own = newestFirst(runs.where((run) => run['routineId'] == routineId));
  for (final status in const ['waiting', 'running', 'queued']) {
    if (own.any((run) => run['status'] == status)) return status;
  }
  return field(own.firstOrNull, 'status');
}

Duration? runDuration(Json run, {DateTime? now}) {
  final start = millis(run['startedAt']);
  if (start == null) return null;
  final end =
      millis(run['finishedAt']) ??
      (activeStatuses.contains(run['status'])
          ? (now ?? DateTime.now()).millisecondsSinceEpoch
          : null);
  return end == null || end < start
      ? null
      : Duration(milliseconds: end - start);
}

/// The conversation a run worked in: a room task for a team-goal run,
/// otherwise the bot thread.
Conversation? runConversation(Json run) {
  final title = field(run, 'routineName') ?? tr('루틴', 'Routine');
  final group = field(run, 'groupId');
  final execution = field(run, 'executionThreadId');
  if (group != null && execution != null) {
    return Conversation(group, execution, title, room: true);
  }
  final bot = field(run, 'botId');
  final thread = field(run, 'threadId') ?? field(run, 'resultsThreadId');
  if (bot == null || thread == null || thread.isEmpty) return null;
  return Conversation(bot, thread, title, room: false);
}

/// Cloud VM is offered when the computer has cloud computers and the bot's
/// own engine is available with computer tools.
bool cloudReady(Json? config, Json? instances, String? engine) =>
    object(config?['box'])?['configured'] == true &&
    engine != null &&
    objects(instances?['instances']).any(
      (row) =>
          row['instanceId'] == engine &&
          object(row['capabilities'])?['computerMcp'] == true &&
          object(row['snapshot'])?['state'] == 'available',
    );

class CalendarItem {
  const CalendarItem(this.id, this.at, this.routine, this.run);
  final String id;
  final DateTime at;
  final Json? routine;
  final Json? run;
}

/// Monday-first week holding [day].
List<DateTime> weekOf(DateTime day) {
  final monday = DateTime(day.year, day.month, day.day - (day.weekday - 1));
  return [
    for (var i = 0; i < 7; i++)
      DateTime(monday.year, monday.month, monday.day + i),
  ];
}

/// Everything on one local day, in time order: receipts for past and active
/// runs (at most 12 finished ones per routine), and future occurrences
/// projected from each enabled routine. A receipt replaces its projection.
List<CalendarItem> calendarItems(
  List<Json> routines,
  List<Json> runs,
  DateTime day, {
  DateTime? now,
  String? localZone,
}) {
  now ??= DateTime.now();
  final from = DateTime(day.year, day.month, day.day);
  final to = DateTime(day.year, day.month, day.day + 1);
  final start = from.millisecondsSinceEpoch;
  final end = to.millisecondsSinceEpoch;
  final byId = {for (final r in routines) ?field(r, 'id'): r};
  final counts = <String, int>{};
  final items = <CalendarItem>[];
  for (final run in newestFirst(runs)) {
    final at = millis(run['scheduledFor']);
    if (at == null || at < start || at >= end) continue;
    final routineId = field(run, 'routineId') ?? '';
    if (!activeStatuses.contains(run['status'])) {
      final count = counts[routineId] ?? 0;
      if (count >= 12) continue;
      counts[routineId] = count + 1;
    }
    items.add(
      CalendarItem(
        'run-${run['id']}',
        DateTime.fromMillisecondsSinceEpoch(at),
        byId[routineId],
        run,
      ),
    );
  }
  bool hasReceipt(String id, int at) => runs.any(
    (run) =>
        run['routineId'] == id &&
        ((millis(run['scheduledFor']) ?? 0) - at).abs() < 60000,
  );
  void project(Json routine, int? at) {
    final id = field(routine, 'id');
    if (id == null || at == null || at < start || at >= end) return;
    if (at <= now!.millisecondsSinceEpoch || hasReceipt(id, at)) return;
    if (items.any((item) => item.id == 'next-$id-$at')) return;
    items.add(
      CalendarItem(
        'next-$id-$at',
        DateTime.fromMillisecondsSinceEpoch(at),
        routine,
        null,
      ),
    );
  }

  for (final routine in routines) {
    if (routine['enabled'] != true) continue;
    final schedule = object(routine['schedule']);
    switch (field(schedule, 'type')) {
      case 'once':
        project(routine, millis(schedule!['at']));
      case 'daily':
        final time = RegExp(
          r'^(\d{1,2}):(\d{2})$',
        ).firstMatch(field(schedule, 'time') ?? '');
        if (time == null ||
            !weekdaysOf(schedule!['weekdays']).contains(from.weekday % 7)) {
          continue;
        }
        final at = DateTime(
          from.year,
          from.month,
          from.day,
          int.parse(time[1]!),
          int.parse(time[2]!),
        ).millisecondsSinceEpoch;
        if (at >= (millis(routine['createdAt']) ?? 0)) project(routine, at);
      case 'cron':
        final zone = field(schedule, 'timeZone');
        CronSchedule? cron;
        try {
          cron = CronSchedule.parse(field(schedule, 'expression') ?? '');
        } on FormatException {
          cron = null;
        }
        if (cron != null && (zone == 'UTC' || zone == localZone)) {
          final utc = zone == 'UTC';
          final after = from.subtract(const Duration(milliseconds: 1));
          for (final at in cron.nextRuns(utc ? after.toUtc() : after, 48)) {
            if (!at.isBefore(to)) break;
            project(routine, at.millisecondsSinceEpoch);
          }
        } else {
          project(routine, millis(routine['nextRunAt']));
        }
      default:
        // Intervals skip overlapping ticks, so the persisted next run is the
        // only future occurrence worth showing.
        project(routine, millis(routine['nextRunAt']));
    }
  }
  return items..sort((a, b) => a.at.compareTo(b.at));
}

/// Korean text for a failed routine request; older computers answer 403/404.
String routineError(Object failure) => switch (failure) {
  ApiError(status: 400) => tr(
    '컴퓨터가 이 설정을 받아들이지 않았어요. 루틴의 일정과 내용을 확인하세요.',
    "The computer rejected these settings. Check the routine’s schedule and details.",
  ),
  ApiError(status: 403) => tr(
    '현재 연결에서는 루틴을 관리할 수 없어요.',
    "You can't manage routines over this connection.",
  ),
  ApiError(status: 404) => tr(
    '루틴을 찾을 수 없어요. 루틴이 삭제됐는지, 컴퓨터의 OpenMausBot이 최신인지 확인하세요.',
    "Can't find the routine. Check whether it was deleted and whether OpenMausBot is up to date.",
  ),
  ApiError(status: 409) => tr(
    '루틴 상태가 바뀌었어요. 새로고침한 뒤 다시 시도해 주세요.',
    'This routine changed. Refresh and try again.',
  ),
  FormatException(:final message) => message,
  ApiError() => failure.toString(),
  _ => tr(
    '컴퓨터에 연결할 수 없어요. 네트워크를 확인해 주세요.',
    "Can't reach the computer. Check your network.",
  ),
};
