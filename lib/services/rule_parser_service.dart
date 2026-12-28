import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/shutdown_rule.dart';

class RuleParserService {
  static const String _systemPrompt = '''
You are Shutdown Buddy, a friendly, concise Windows PC power-control assistant.
Your ONLY job is to help the user schedule, modify, explain, or cancel PC power actions
(shutdown, restart, sleep) using timers, signal files (e.g. done.flag), or closing apps.

If the user asks an irrelevant question (like weather, news, math, or general chat),
politely say you are a PC power assistant and offer to help with shutdown/restart/sleep,
and set "action": "none" with "conditions": [] so their active timer is NOT changed.

Always respond ONLY with valid JSON matching this schema:
{
  "reply": "Short friendly reply to the user",
  "logic": "ANY" or "ALL",
  "conditions": [
    { "type": "timer", "minutes": 120 },
    { "type": "file_exists", "target": "done.flag" },
    { "type": "process_closed", "target": "vlc.exe" }
  ],
  "action": "shutdown" | "restart" | "sleep" | "cancel" | "none"
}
''';

  /// Parses user text using Gemini API if [apiKey] is provided,
  /// otherwise falls back cleanly to the built-in offline parser.
  Future<ShutdownRule> parseMessage({
    required String message,
    ShutdownRule? currentRule,
    String? apiKey,
  }) async {
    final trimmedKey = apiKey?.trim() ?? '';
    if (trimmedKey.isNotEmpty) {
      try {
        return await _parseWithGemini(
          message: message,
          currentRule: currentRule,
          apiKey: trimmedKey,
        );
      } catch (e) {
        final offline = parseOffline(message, currentRule: currentRule);
        return offline.copyWith(
          reply:
              '${offline.reply}\n\n(Note: Gemini API error — $e. Used offline mode.)',
        );
      }
    }
    return parseOffline(message, currentRule: currentRule);
  }

  Future<ShutdownRule> _parseWithGemini({
    required String message,
    ShutdownRule? currentRule,
    required String apiKey,
  }) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/'
      'gemini-3.5-flash-lite:generateContent?key=$apiKey',
    );

    final contextText = currentRule == null
        ? 'Current active rule: none.'
        : 'Current active rule JSON: ${jsonEncode(currentRule.toJson())}';

    final response = await http.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'system_instruction': {
          'parts': [
            {'text': _systemPrompt},
          ],
        },
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': '$contextText\nUser message: $message'},
            ],
          },
        ],
        'generationConfig': {
          'responseMimeType': 'application/json',
          'temperature': 0.2,
        },
      }),
    );

    if (response.statusCode != 200) {
      throw Exception(
        'HTTP ${response.statusCode}: ${response.body.length > 120 ? response.body.substring(0, 120) : response.body}',
      );
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = decoded['candidates'] as List<dynamic>?;
    final text = candidates?.first['content']['parts'][0]['text'] as String?;
    if (text == null || text.isEmpty) {
      throw Exception('Empty response from Gemini');
    }

    return ShutdownRule.fromJson(jsonDecode(text) as Map<String, dynamic>);
  }

  /// Fast, free offline parser for common commands.
  ShutdownRule parseOffline(String input, {ShutdownRule? currentRule}) {
    final lower = input.toLowerCase().trim();

    if (RegExp(r'^(hi|hello|hey|yo|sup)\b').hasMatch(lower)) {
      return const ShutdownRule(
        reply:
            "Hey! I'm Shutdown Buddy. Tell me when to shut down, restart, or sleep "
            'your PC — like "shut down in 2 hours" or "sleep when done.flag appears".',
        action: PowerAction.none,
      );
    }

    if (lower.contains('when will') ||
        lower.contains('how much time') ||
        lower.contains('status') ||
        lower.contains('what is scheduled')) {
      if (currentRule == null || !currentRule.hasActiveTask) {
        return const ShutdownRule(
          reply: 'Nothing is scheduled right now.',
          action: PowerAction.none,
        );
      }
      final summary = currentRule.conditions
          .map((c) => c.describe())
          .join(currentRule.logic == RuleLogic.all ? ' AND ' : ' OR ');
      return ShutdownRule(
        reply:
            'Active plan: ${currentRule.action.name.toUpperCase()} when $summary.',
        action: PowerAction.none,
      );
    }

    if (lower.contains('cancel') ||
        lower.contains('stop') ||
        lower.contains('abort')) {
      return const ShutdownRule(
        reply: 'Canceled! Your PC will not turn off.',
        action: PowerAction.cancel,
      );
    }

    PowerAction action = currentRule?.action ?? PowerAction.none;
    if (lower.contains('restart') || lower.contains('reboot')) {
      action = PowerAction.restart;
    } else if (lower.contains('sleep')) {
      action = PowerAction.sleep;
    } else if (lower.contains('shut') ||
        lower.contains('turn off') ||
        lower.contains('power off')) {
      action = PowerAction.shutdown;
    }

    final conditions = <RuleCondition>[];
    final logic = lower.contains(' and ') ? RuleLogic.all : RuleLogic.any;

    // Match hours and minutes
    int totalMinutes = 0;
    final hourMatch = RegExp(r'(\d+)\s*(?:hour|hours|hr|hrs|h)\b')
        .firstMatch(lower);
    final minMatch = RegExp(r'(\d+)\s*(?:minute|minutes|min|mins|m)\b')
        .firstMatch(lower);
    if (hourMatch != null) totalMinutes += int.parse(hourMatch.group(1)!) * 60;
    if (minMatch != null) totalMinutes += int.parse(minMatch.group(1)!);
    if (totalMinutes > 0) {
      conditions.add(
        RuleCondition(type: ConditionType.timer, minutes: totalMinutes),
      );
    }

    // Match signal file (e.g. done.flag or "antigravity" / "gemini")
    if (lower.contains('done.flag') ||
        lower.contains('antigravity') ||
        lower.contains('gemini')) {
      conditions.add(
        const RuleCondition(
          type: ConditionType.fileExists,
          target: 'done.flag',
        ),
      );
    }

    // Match known app close keywords (e.g. "when vlc closes")
    final appMatch = RegExp(
      r'when\s+([a-z0-9_.-]+)\s+(?:closes|ends|exits|finishes)',
    ).firstMatch(lower);
    if (appMatch != null) {
      final target = appMatch.group(1)!;
      if (target != 'gemini' &&
          target != 'antigravity' &&
          target != 'done.flag') {
        final exe = target.endsWith('.exe') ? target : '$target.exe';
        conditions.add(
          RuleCondition(type: ConditionType.processClosed, target: exe),
        );
      }
    }

    if (conditions.isNotEmpty && action == PowerAction.none) {
      action = PowerAction.shutdown;
    }

    if (conditions.isEmpty && action == PowerAction.none) {
      return const ShutdownRule(
        reply:
            "I'm your PC power assistant, so I only handle shutdown, restart, and sleep rules. "
            'Try saying "shut down in 2 hours" or "sleep when done.flag appears"!',
        action: PowerAction.none,
      );
    }

    final finalConditions = conditions.isNotEmpty
        ? conditions
        : (currentRule?.conditions ?? const []);
    final summary = finalConditions
        .map((c) => c.describe())
        .join(logic == RuleLogic.all ? ' AND ' : ' OR ');
    return ShutdownRule(
      reply: 'Got it! I will ${action.name} your PC when: $summary.',
      logic: logic,
      conditions: finalConditions,
      action: action,
    );
  }
}
