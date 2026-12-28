import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models/shutdown_rule.dart';
import 'services/rule_parser_service.dart';
import 'services/windows_power_service.dart';

void main() {
  runApp(const ShutdownBuddyApp());
}

class ShutdownBuddyApp extends StatelessWidget {
  const ShutdownBuddyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Shutdown Buddy',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6366F1),
          brightness: Brightness.dark,
          surface: const Color(0xFF0F172A),
        ),
        scaffoldBackgroundColor: const Color(0xFF0B1120),
        cardTheme: CardThemeData(
          color: const Color(0xFF1E293B),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: Color(0xFF334155)),
          ),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _parser = RuleParserService();
  final _power = WindowsPowerService();
  final _chatCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _fileCtrl = TextEditingController(text: 'done.flag');
  final _processCtrl = TextEditingController();

  final List<ChatMessage> _messages = [
    ChatMessage(
      isUser: false,
      text:
          "Hey! I'm Shutdown Buddy. Tell me when to shut down, restart, or sleep "
          'your PC — like "shut down in 2 hours" or "sleep when done.flag appears".',
    ),
  ];

  ShutdownRule? _activeRule;
  DateTime? _timerTarget;
  Duration? _remaining;
  Timer? _tickTimer;
  bool _isBusy = false;
  bool _dryRun = true;
  PowerAction _manualAction = PowerAction.shutdown;
  String _apiKey = '';
  bool _isCheckingWatchers = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _chatCtrl.dispose();
    _scrollCtrl.dispose();
    _fileCtrl.dispose();
    _processCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _apiKey = prefs.getString('gemini_api_key') ?? '';
      _dryRun = prefs.getBool('dry_run') ?? true;
    });
  }

  Future<void> _saveApiKey(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('gemini_api_key', key.trim());
    setState(() => _apiKey = key.trim());
  }

  Future<void> _setDryRun(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dry_run', value);
    setState(() => _dryRun = value);
  }

  void _addMessage(bool isUser, String text) {
    setState(() => _messages.add(ChatMessage(isUser: isUser, text: text)));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage([String? preset]) async {
    final text = (preset ?? _chatCtrl.text).trim();
    if (text.isEmpty || _isBusy) return;
    if (preset == null) _chatCtrl.clear();

    _addMessage(true, text);
    setState(() => _isBusy = true);

    try {
      final result = await _parser.parseMessage(
        message: text,
        currentRule: _activeRule,
        apiKey: _apiKey,
      );

      _addMessage(false, result.reply);

      if (result.action == PowerAction.cancel) {
        await _cancelActiveRule(notify: false);
      } else if (result.hasActiveTask) {
        _applyRule(result);
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  void _applyRule(ShutdownRule rule) {
    _tickTimer?.cancel();
    DateTime? target;
    for (final c in rule.conditions) {
      if (c.type == ConditionType.timer && (c.minutes ?? 0) > 0) {
        target = DateTime.now().add(Duration(minutes: c.minutes!));
        break;
      }
    }

    setState(() {
      _activeRule = rule;
      _timerTarget = target;
      _remaining = target != null ? target.difference(DateTime.now()) : null;
    });

    _tickTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _evaluateRule(),
    );
  }

  Future<void> _evaluateRule() async {
    final rule = _activeRule;
    if (rule == null || !rule.hasActiveTask || _isCheckingWatchers) return;
    _isCheckingWatchers = true;

    try {
      final updated = <RuleCondition>[];
      for (final c in rule.conditions) {
        bool met = c.isMet;
        if (c.type == ConditionType.timer && _timerTarget != null) {
          final diff = _timerTarget!.difference(DateTime.now());
          _remaining = diff.isNegative ? Duration.zero : diff;
          met = diff.isNegative || diff.inSeconds <= 0;
        } else if (c.type == ConditionType.fileExists && c.target != null) {
          met = await _power.doesFileExist(c.target!);
        } else if (c.type == ConditionType.processClosed && c.target != null) {
          met = await _power.isProcessClosed(c.target!);
        }
        updated.add(c.copyWith(isMet: met));
      }

      final shouldTrigger = rule.logic == RuleLogic.all
          ? updated.every((c) => c.isMet)
          : updated.any((c) => c.isMet);

      if (!mounted) return;
      setState(() {
        _activeRule = rule.copyWith(conditions: updated);
      });

      if (shouldTrigger) {
        _tickTimer?.cancel();
        final status = await _power.executeAction(
          rule.action,
          dryRun: _dryRun,
          warningSeconds: 60,
        );
        _addMessage(false, status);
        if (mounted) {
          setState(() {
            _activeRule = null;
            _timerTarget = null;
            _remaining = null;
          });
        }
      }
    } finally {
      _isCheckingWatchers = false;
    }
  }

  Future<void> _cancelActiveRule({bool notify = true}) async {
    _tickTimer?.cancel();
    setState(() {
      _activeRule = null;
      _timerTarget = null;
      _remaining = null;
    });
    final status = await _power.executeAction(
      PowerAction.cancel,
      dryRun: _dryRun,
    );
    if (notify) {
      _addMessage(false, status);
    }
  }

  void _startQuickTimer(int minutes) {
    final rule = ShutdownRule(
      reply: 'Scheduled ${_manualAction.name} in $minutes minutes.',
      logic: RuleLogic.any,
      conditions: [RuleCondition(type: ConditionType.timer, minutes: minutes)],
      action: _manualAction,
    );
    _addMessage(false, rule.reply);
    _applyRule(rule);
  }

  void _startFileWatcher() {
    final path = _fileCtrl.text.trim();
    if (path.isEmpty) return;
    final rule = ShutdownRule(
      reply:
          'Watching for "$path" → will ${_manualAction.name} when it appears.',
      logic: RuleLogic.any,
      conditions: [RuleCondition(type: ConditionType.fileExists, target: path)],
      action: _manualAction,
    );
    _addMessage(false, rule.reply);
    _applyRule(rule);
  }

  void _startProcessWatcher() {
    final proc = _processCtrl.text.trim();
    if (proc.isEmpty) return;
    final rule = ShutdownRule(
      reply: 'Watching "$proc" → will ${_manualAction.name} when it closes.',
      logic: RuleLogic.any,
      conditions: [
        RuleCondition(type: ConditionType.processClosed, target: proc),
      ],
      action: _manualAction,
    );
    _addMessage(false, rule.reply);
    _applyRule(rule);
  }

  String _formatDuration(Duration? d) {
    if (d == null) return '--:--:--';
    final total = d.isNegative ? 0 : d.inSeconds;
    final h = (total ~/ 3600).toString().padLeft(2, '0');
    final m = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  void _openSettingsDialog() {
    final keyCtrl = TextEditingController(text: _apiKey);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text('Settings'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Gemini API Key (optional)',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              const Text(
                'Leave blank to use the free offline parser. '
                'Add a Gemini key for complex multi-layer commands.',
                style: TextStyle(fontSize: 12, color: Colors.white70),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: keyCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  hintText: 'AIza...',
                  filled: true,
                  fillColor: const Color(0xFF0F172A),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              _saveApiKey('');
              Navigator.pop(context);
            },
            child: const Text('Clear'),
          ),
          FilledButton(
            onPressed: () {
              _saveApiKey(keyCtrl.text);
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAiMode = _apiKey.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        title: const Row(
          children: [
            Icon(Icons.power_settings_new_rounded, color: Color(0xFF818CF8)),
            SizedBox(width: 10),
            Text(
              'Shutdown Buddy',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: isAiMode
                  ? const Color(0xFF312E81)
                  : const Color(0xFF1E293B),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isAiMode
                    ? const Color(0xFF818CF8)
                    : const Color(0xFF475569),
              ),
            ),
            child: Text(
              isAiMode ? 'Gemini AI' : 'Offline Mode',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Settings',
            onPressed: _openSettingsDialog,
            icon: const Icon(Icons.settings_outlined),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            // Left Panel: AI Chat
            Expanded(
              flex: 3,
              child: Card(
                child: Column(
                  children: [
                    Expanded(
                      child: ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.all(16),
                        itemCount: _messages.length,
                        itemBuilder: (context, index) {
                          final msg = _messages[index];
                          return Align(
                            alignment: msg.isUser
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              constraints: const BoxConstraints(maxWidth: 460),
                              decoration: BoxDecoration(
                                color: msg.isUser
                                    ? const Color(0xFF4F46E5)
                                    : const Color(0xFF0F172A),
                                borderRadius: BorderRadius.circular(14),
                                border: msg.isUser
                                    ? null
                                    : Border.all(
                                        color: const Color(0xFF334155),
                                      ),
                              ),
                              child: SelectableText(msg.text),
                            ),
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _chip('Shut down in 2 hours'),
                            _chip('Sleep in 30m'),
                            _chip('Shut down when done.flag appears'),
                            _chip('Cancel'),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _chatCtrl,
                              onSubmitted: (_) => _sendMessage(),
                              decoration: InputDecoration(
                                hintText: 'Type a command (e.g. "shut down in 2 hours")...',
                                filled: true,
                                fillColor: const Color(0xFF0F172A),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: _isBusy ? null : () => _sendMessage(),
                            icon: const Icon(Icons.send_rounded, size: 18),
                            label: const Text('Send'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 16),
            // Right Panel: Active Rule + Manual Controls
            Expanded(
              flex: 2,
              child: ListView(
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Active Rule',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (_activeRule == null) ...[
                            const Text(
                              'No active rule scheduled.',
                              style: TextStyle(color: Colors.white60),
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: () => _cancelActiveRule(),
                                icon: const Icon(Icons.cancel_outlined),
                                label: const Text('Abort Windows Shutdown'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.redAccent,
                                  side: const BorderSide(color: Colors.redAccent),
                                ),
                              ),
                            ),
                          ]
                          else ...[
                            Text(
                              'Action: ${_activeRule!.action.name.toUpperCase()} '
                              '(${_activeRule!.logic == RuleLogic.all ? "ALL" : "ANY"})',
                              style: const TextStyle(
                                color: Color(0xFF818CF8),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (_timerTarget != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _formatDuration(_remaining),
                                style: const TextStyle(
                                  fontSize: 32,
                                  fontWeight: FontWeight.bold,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            ..._activeRule!.conditions.map(
                              (c) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(
                                      c.isMet
                                          ? Icons.check_circle
                                          : Icons.radio_button_unchecked,
                                      size: 16,
                                      color: c.isMet
                                          ? Colors.greenAccent
                                          : Colors.white54,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(child: Text(c.describe())),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: () => _cancelActiveRule(),
                                icon: const Icon(Icons.cancel_outlined),
                                label: const Text('Cancel Active Rule'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.redAccent,
                                  side: const BorderSide(
                                    color: Colors.redAccent,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Manual Controls',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Dry Run (Safe Test Mode)'),
                            subtitle: const Text(
                              'Simulates action instead of shutting down',
                              style: TextStyle(fontSize: 12),
                            ),
                            value: _dryRun,
                            onChanged: _setDryRun,
                          ),
                          const SizedBox(height: 8),
                          DropdownButtonFormField<PowerAction>(
                            value: _manualAction,
                            decoration: const InputDecoration(
                              labelText: 'Action',
                              border: OutlineInputBorder(),
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: PowerAction.shutdown,
                                child: Text('Shutdown'),
                              ),
                              DropdownMenuItem(
                                value: PowerAction.restart,
                                child: Text('Restart'),
                              ),
                              DropdownMenuItem(
                                value: PowerAction.sleep,
                                child: Text('Sleep'),
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _manualAction = v);
                            },
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.tonal(
                                onPressed: () => _startQuickTimer(30),
                                child: const Text('30m'),
                              ),
                              FilledButton.tonal(
                                onPressed: () => _startQuickTimer(60),
                                child: const Text('1h'),
                              ),
                              FilledButton.tonal(
                                onPressed: () => _startQuickTimer(120),
                                child: const Text('2h'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _fileCtrl,
                                  decoration: const InputDecoration(
                                    labelText: 'Watch signal file',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _startFileWatcher,
                                child: const Text('Watch'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _processCtrl,
                                  decoration: const InputDecoration(
                                    labelText: 'Watch app (e.g. vlc.exe)',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _startProcessWatcher,
                                child: const Text('Watch'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label) {
    return Padding(
      padding: const EdgeInsets.only(right: 6, bottom: 4),
      child: ActionChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        onPressed: _isBusy ? null : () => _sendMessage(label),
      ),
    );
  }
}
