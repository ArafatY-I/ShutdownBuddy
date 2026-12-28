enum PowerAction { none, shutdown, restart, sleep, hibernate, lock, cancel }

enum RuleLogic { any, all }

enum ConditionType {
  timer,
  atTime,
  audioSilent,
  cpuIdle,
  networkIdle,
  batteryBelow,
  userIdle,
  fileExists,
  fileIdle,
  processClosed,
  windowTitleMissing,
}

class SystemTelemetry {
  final double cpuPercent;
  final double networkKbps;
  final bool isAudioPlaying;
  final int? batteryPercent;
  final bool isCharging;
  final int userIdleSeconds;
  final List<String> topProcesses;
  final DateTime updatedAt;

  const SystemTelemetry({
    this.cpuPercent = 0,
    this.networkKbps = 0,
    this.isAudioPlaying = false,
    this.batteryPercent,
    this.isCharging = true,
    this.userIdleSeconds = 0,
    this.topProcesses = const [],
    required this.updatedAt,
  });

  factory SystemTelemetry.empty() => SystemTelemetry(updatedAt: DateTime.now());
}

class RuleCondition {
  final ConditionType type;
  final int? minutes;
  final int? seconds;
  final double? threshold;
  final String? target;
  final bool negate;
  final bool isMet;
  final int consecutiveSecondsMet;

  const RuleCondition({
    required this.type,
    this.minutes,
    this.seconds,
    this.threshold,
    this.target,
    this.negate = false,
    this.isMet = false,
    this.consecutiveSecondsMet = 0,
  });

  int get requiredSustainSeconds {
    if (seconds != null && seconds! > 0) return seconds!;
    return switch (type) {
      ConditionType.audioSilent => 15,
      ConditionType.cpuIdle => 30,
      ConditionType.networkIdle => 20,
      ConditionType.fileIdle => 15,
      _ => 0,
    };
  }

  RuleCondition copyWith({
    ConditionType? type,
    int? minutes,
    int? seconds,
    double? threshold,
    String? target,
    bool? negate,
    bool? isMet,
    int? consecutiveSecondsMet,
  }) {
    return RuleCondition(
      type: type ?? this.type,
      minutes: minutes ?? this.minutes,
      seconds: seconds ?? this.seconds,
      threshold: threshold ?? this.threshold,
      target: target ?? this.target,
      negate: negate ?? this.negate,
      isMet: isMet ?? this.isMet,
      consecutiveSecondsMet:
          consecutiveSecondsMet ?? this.consecutiveSecondsMet,
    );
  }

  Map<String, dynamic> toJson() => {
        'type': switch (type) {
          ConditionType.timer => 'timer',
          ConditionType.atTime => 'at_time',
          ConditionType.audioSilent => 'audio_silent',
          ConditionType.cpuIdle => 'cpu_idle',
          ConditionType.networkIdle => 'network_idle',
          ConditionType.batteryBelow => 'battery_below',
          ConditionType.userIdle => 'user_idle',
          ConditionType.fileExists => 'file_exists',
          ConditionType.fileIdle => 'file_idle',
          ConditionType.processClosed => 'process_closed',
          ConditionType.windowTitleMissing => 'window_title_missing',
        },
        if (minutes != null) 'minutes': minutes,
        if (seconds != null) 'seconds': seconds,
        if (threshold != null) 'threshold': threshold,
        if (target != null) 'target': target,
        if (negate) 'negate': true,
      };

  factory RuleCondition.fromJson(Map<String, dynamic> json) {
    final typeStr = (json['type'] as String? ?? 'timer').toLowerCase().trim();
    final type = switch (typeStr) {
      'at_time' || 'clock' || 'time' => ConditionType.atTime,
      'audio_silent' || 'media_stopped' || 'silent' => ConditionType.audioSilent,
      'cpu_idle' || 'cpu_low' => ConditionType.cpuIdle,
      'network_idle' || 'download_done' || 'net_idle' => ConditionType.networkIdle,
      'battery_below' || 'battery_low' => ConditionType.batteryBelow,
      'user_idle' || 'afk' => ConditionType.userIdle,
      'file_exists' || 'file' => ConditionType.fileExists,
      'file_idle' || 'file_unchanged' => ConditionType.fileIdle,
      'process_closed' || 'process' => ConditionType.processClosed,
      'window_title_missing' || 'window_closed' => ConditionType.windowTitleMissing,
      _ => ConditionType.timer,
    };
    return RuleCondition(
      type: type,
      minutes: (json['minutes'] as num?)?.toInt(),
      seconds: (json['seconds'] as num?)?.toInt(),
      threshold: (json['threshold'] as num?)?.toDouble(),
      target: json['target'] as String?,
      negate: json['negate'] as bool? ?? false,
    );
  }

  String describe() {
    final prefix = negate ? 'NOT: ' : '';
    final base = switch (type) {
      ConditionType.timer => 'Timer: ${minutes ?? 0} min',
      ConditionType.atTime => 'Clock time: ${target ?? "00:00"}',
      ConditionType.audioSilent =>
        'Media/Audio silent (${requiredSustainSeconds}s)',
      ConditionType.cpuIdle =>
        'CPU < ${(threshold ?? 10).toStringAsFixed(0)}% for ${requiredSustainSeconds}s',
      ConditionType.networkIdle =>
        'Network < ${(threshold ?? 50).toStringAsFixed(0)} KB/s for ${requiredSustainSeconds}s',
      ConditionType.batteryBelow =>
        'Battery <= ${(threshold ?? 15).toStringAsFixed(0)}%',
      ConditionType.userIdle => 'AFK / No input for ${minutes ?? 15} min',
      ConditionType.fileExists => 'File appears: ${target ?? "done.flag"}',
      ConditionType.fileIdle =>
        'File unchanged (${requiredSustainSeconds}s): ${target ?? ""}',
      ConditionType.processClosed => 'App closes: ${target ?? "unknown"}',
      ConditionType.windowTitleMissing =>
        'Window closes: "${target ?? ""}"',
    };
    return '$prefix$base';
  }
}

class ShutdownRule {
  final String reply;
  final RuleLogic logic;
  final List<RuleCondition> conditions;
  final PowerAction action;

  const ShutdownRule({
    required this.reply,
    this.logic = RuleLogic.any,
    this.conditions = const [],
    this.action = PowerAction.none,
  });

  bool get hasActiveTask =>
      (action == PowerAction.shutdown ||
          action == PowerAction.restart ||
          action == PowerAction.sleep ||
          action == PowerAction.hibernate ||
          action == PowerAction.lock) &&
      conditions.isNotEmpty;

  ShutdownRule copyWith({
    String? reply,
    RuleLogic? logic,
    List<RuleCondition>? conditions,
    PowerAction? action,
  }) {
    return ShutdownRule(
      reply: reply ?? this.reply,
      logic: logic ?? this.logic,
      conditions: conditions ?? this.conditions,
      action: action ?? this.action,
    );
  }

  Map<String, dynamic> toJson() => {
        'reply': reply,
        'logic': logic == RuleLogic.all ? 'ALL' : 'ANY',
        'conditions': conditions.map((c) => c.toJson()).toList(),
        'action': action.name,
      };

  factory ShutdownRule.fromJson(Map<String, dynamic> json) {
    final logicStr = (json['logic'] as String? ?? 'ANY').toUpperCase();
    final actionStr = (json['action'] as String? ?? 'none').toLowerCase();
    final action = switch (actionStr) {
      'shutdown' => PowerAction.shutdown,
      'restart' || 'reboot' => PowerAction.restart,
      'sleep' => PowerAction.sleep,
      'hibernate' => PowerAction.hibernate,
      'lock' => PowerAction.lock,
      'cancel' || 'abort' => PowerAction.cancel,
      _ => PowerAction.none,
    };
    final rawList = json['conditions'] as List<dynamic>? ?? const [];
    return ShutdownRule(
      reply: json['reply'] as String? ?? 'Updated your plan.',
      logic: logicStr == 'ALL' ? RuleLogic.all : RuleLogic.any,
      conditions: rawList
          .whereType<Map<String, dynamic>>()
          .map(RuleCondition.fromJson)
          .toList(),
      action: action,
    );
  }
}

class ChatMessage {
  final bool isUser;
  final String text;
  final DateTime timestamp;
  final ShutdownRule? attachedRule;

  ChatMessage({
    required this.isUser,
    required this.text,
    this.attachedRule,
    DateTime? timestamp,
  }) : timestamp = timestamp ?? DateTime.now();
}
