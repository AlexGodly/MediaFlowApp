// The Log tab: MediaFlow Recommends plus the website's whole logging form —
// Quick (progress reached / amount) and Advanced (episode by episode, with
// seasons, runtimes and times), multi-title logs and notes. The open form is the
// account's shared draft, so it continues on the website and vice versa.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/account_controller.dart';
import '../data/account_ops.dart';
import '../data/app_prefs.dart';
import '../logic/goal_xp.dart' show GoalXPConfig;
import '../logic/log_arrange.dart';
import '../logic/log_draft.dart';
import '../logic/title_units.dart' show titleUnit, titleSecondsPerUnit;
import '../logic/title_parts.dart';
import '../logic/rec_submit.dart';
import '../logic/recommend.dart';
import '../logic/resume.dart';
import '../logic/task_progress.dart';
import '../logic/xp_preview.dart';
import '../state/models.dart';
import '../util/js.dart';
import '../logic/consuming.dart';
import '../logic/custom_status.dart' show activePin;
import 'amount_adder.dart';
import 'collections_screen.dart' show pickLibraryTitles;
import 'discord_card.dart' show DiscordActivityCard;
import 'discord_settings.dart' show clearConsuming, pickDiscordName, setConsumingSource, showOnDiscord, stopShowingOnDiscord;
import 'extras_screen.dart' show OnThisDayCard;
import 'floating_dock.dart' show DockAction, FloatingDock;
import 'log_sheet.dart';
import 'home_shell.dart' show Section;
import 'logging_library.dart';
import '../platform/discord_presence.dart' show DiscordPresence;
import 'presence.dart';
import 'progress_cards.dart';
import 'reroll_history.dart';
import 'runtime_tools.dart';
import 'task_progress_card.dart';
import 'theme.dart';
import 'title_screen.dart' show TitleEditor, openTitle;
import 'widgets.dart';

String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

String _num(Object? v) => fmtNumber(jsNum(v));

/// The Log page names every category's unit "unit" / "units" (the category's own
/// unit is still saved with the account; only the words shown here change).
String _units(Object? unit, num count) => count == 1 ? 'unit' : 'units';

/// Inside a title's own logging controls the category's word is used
/// ("Log Episode", "Episode reached", "+3 chapters"); everywhere else "units".
String _word(String unit, num count) => unitLabel(unit, count);

const int _stepLimit = 999999;

String _hms(num seconds) {
  final s = seconds.round();
  final h = s ~/ 3600, m = s % 3600 ~/ 60, r = s % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
}

String _when(num ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
  return '${fmtDay(isoDay(d))} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

T _clone<T>(T v) => jsonDecode(jsonEncode(v)) as T;

/// Plain number for an editable field (no thousands separators).
String _plain(Object? v) {
  final n = jsNum(v);
  return n == n.truncateToDouble() ? n.toInt().toString() : n.toString();
}

class LogScreen extends StatefulWidget {
  const LogScreen({super.key, required this.account});
  final AccountController account;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  // The open form (null when closed): a local copy of the shared draft.
  Map<String, dynamic>? _task;
  Map<String, dynamic>? _logDraft;
  Map<String, dynamic> _entryDraft = {};
  Object? _ui;
  int _draftAt = 0;
  int _formGen = 0; // bumps when the form is replaced (opened, or adopted from elsewhere)

  PickerState _picker = PickerState();
  XpPreview? _xp;
  bool _xpBusy = false;
  int _xpGen = 0;
  Timer? _xpTimer;

  bool _busy = false;
  String? _error;
  final _note = TextEditingController();
  Timer? _noteTimer;

  AccountController get account => widget.account;

  @override
  void initState() {
    super.initState();
    _adopt();
    account.addListener(_onAccount);
    account.startLiveDraft(); // follow a log continued on the website
    FloatingDock.openLoggingLibrary.addListener(_onDockOpen);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onDockOpen());
  }

  @override
  void dispose() {
    PresenceHub.instance.liveLog = null;
    account.removeListener(_onAccount);
    account.stopLiveDraft();
    FloatingDock.openLoggingLibrary.removeListener(_onDockOpen);
    FloatingDock.extras.value = const [];
    _noteTimer?.cancel();
    _xpTimer?.cancel();
    _note.dispose();
    super.dispose();
  }

  void _onAccount() {
    if (!mounted) return;
    final adopted = _adopt();
    // 12.2.2: the floating task progress follows settings (Task progress
    // finishes at, the MediaFlow system, categories…) and new logs at once.
    final card = _cardKey();
    final changed = card != _lastCardKey;
    _lastCardKey = card;
    if (adopted || (changed && _task != null)) setState(() {});
  }

  String _lastCardKey = '';
  String _cardKey() {
    final view = account.view;
    if (view == null) return '';
    final st = asMap(view.state['settings']) ?? const <String, dynamic>{};
    return jsonEncode([
      for (final k in const [
        'v405ShowFloatingTaskProgress', 'mf565TaskFinish', 'mf565TaskOver', 'mf582System', 'mf582BalancedMinutes',
        'mf582BalanceWindow', 'mf582CategoryGroups', 'mf582CatchupMaxMinutes', 'v480CategoryClasses', 'mf587Since',
      ])
        st[k],
      asList(view.state['sessions']).length,
      view.state['categories'],
    ]);
  }

  /// Takes a newer draft (or a closed form) from the account — e.g. one
  /// continued on the website. Returns true if the local form changed.
  bool _adopt() {
    final view = account.view;
    if (view == null) return false;
    final logging = readLogging(view.state);
    if (logging == null) return false;
    final at = jsNum(logging['modifiedAt']).toInt();
    if (at <= _draftAt) return false;
    _draftAt = at;
    _formGen++;
    _ui = logging['ui'];
    _picker = PickerState.fromUi(logging['ui']);
    final task = asMap(logging['currentTask']);
    if (logging['active'] == true && task != null) {
      _task = task;
      _logDraft = asMap(logging['logDraft']) ?? <String, dynamic>{};
      _entryDraft = asMap(logging['entryDraft']) ?? <String, dynamic>{'title': '', 'qty': 1};
      _note.text = jsStr(_logDraft!['note']);
      _scheduleXp();
    } else {
      _closeLocal();
    }
    return true;
  }

  void _closeLocal() {
    _task = null;
    _logDraft = null;
    _entryDraft = {};
    _note.clear();
    _error = null;
    _xp = null;
    _xpKey = '';
    _xpGen++;
  }

  LogDraftEditor? _editor(AccountView view) {
    if (_task == null || _logDraft == null) return null;
    return LogDraftEditor(state: view.state, task: _task!, logDraft: _logDraft!, entryDraft: _entryDraft);
  }

  /// Runs a form action, keeps the result and saves the shared draft.
  void _edit(String? Function(LogDraftEditor ed) action) {
    final view = account.view;
    final ed = view == null ? null : _editor(view);
    if (ed == null) return;
    final message = action(ed);
    setState(() {
      _entryDraft = ed.entryDraft;
      _error = message;
    });
    _saveDraft();
  }

  void _saveDraft({bool xp = true}) {
    final task = _task, draft = _logDraft;
    if (task == null || draft == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _draftAt = now > _draftAt ? now : _draftAt + 1;
    _ui = {...?asMap(_ui), ..._picker.toUi()};
    unawaited(account.saveDraft(
      activeLogging(task: task, logDraft: draft, entryDraft: _entryDraft, modifiedAt: _draftAt, ui: _ui),
    ));
    if (xp) _scheduleXp();
  }

  /// Recomputes "XP for this log" shortly after the draft stops changing.
  /// The trial save runs in the background, one at a time; changes made while
  /// it runs are picked up by one more run.
  String _xpKey = '';
  bool _xpRunning = false;
  bool _xpAgain = false;

  String _currentXpKey() => '${jsStr(_task?['id'])}|${jsonEncode(_logDraft)}';

  void _scheduleXp() {
    // Nothing that affects XP changed (e.g. a filter or collapse toggle).
    if (_currentXpKey() == _xpKey && _xp != null) return;
    _xpTimer?.cancel();
    _xpTimer = Timer(const Duration(milliseconds: 650), _runXp);
  }

  void _runXp() {
    if (!mounted) return;
    if (_xpRunning) {
      _xpAgain = true;
      return;
    }
    final task = _task, draft = _logDraft;
    if (account.view == null || task == null || draft == null) return;
    final key = _currentXpKey();
    if (key == _xpKey && _xp != null) return;
    final gen = ++_xpGen;
    _xpRunning = true;
    setState(() => _xpBusy = true);
    account.previewXp(task, draft).then((xp) {
      if (!mounted || gen != _xpGen) return;
      _xpKey = key;
      setState(() {
        _xp = xp;
        _xpBusy = false;
      });
    }, onError: (Object e) {
      if (mounted && gen == _xpGen) setState(() => _xpBusy = false);
    }).whenComplete(() {
      _xpRunning = false;
      if (_xpAgain && mounted) {
        _xpAgain = false;
        _runXp();
      }
    });
  }

  Future<void> _closeForm() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    _draftAt = now > _draftAt ? now : _draftAt + 1;
    setState(_closeLocal);
    await account.saveDraft(inactiveLogging(_draftAt));
  }

  Future<void> _action(TaskAction action) async {
    setState(() => _busy = true);
    try {
      if (action == TaskAction.reroll || action == TaskAction.skip || action == TaskAction.end) {
        _draftAt = DateTime.now().millisecondsSinceEpoch;
        _closeLocal();
      }
      final done = await account.taskAction(action);
      if (!mounted) return;
      if (!done && action == TaskAction.rerollTitle) {
        _snack('No other eligible Library titles are available in this category.');
      }
      // A title reroll while the form is open keeps the form on the new title.
      if (action == TaskAction.rerollTitle && _task != null) {
        final current = asMap(account.view?.state['currentTask']);
        if (current != null) {
          setState(() => _task = _clone(current));
          _saveDraft();
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openForm(Map<String, dynamic> task) {
    final view = account.view;
    if (view == null) return;
    final ed = LogDraftEditor.open(view.state, _clone(task));
    setState(() {
      _formGen++;
      _task = ed.task;
      _logDraft = ed.logDraft;
      _entryDraft = ed.entryDraft;
      _error = null;
      _note.clear();
      _xp = null;
    });
    // Like the website, the recommended title is one tap away ("Add
    // recommended title") rather than added for you, so Quick / Advanced can
    // still be switched before any title is in the log.
    _saveDraft();
  }

  /// Adds Library titles to the log (`v378QuickAdd` / bulk add).
  int _quickAdd(List<String> ids) {
    final view = account.view;
    final ed = view == null ? null : _editor(view);
    if (ed == null) return 0;
    var n = 0;
    for (final id in ids) {
      if (ed.quickAdd(id, defer: true) == null) n++;
    }
    if (n > 0) ed.syncAfterAdd();
    setState(() {});
    if (n > 0) _saveDraft();
    return n;
  }

  void _addNewTitle(String title) => _edit((ed) => ed.addNewTitle(title));

  /// "Add recommended title": adds it, or opens it if it's already in the log.
  void _addRecommended() {
    final id = jsStr(_task?['libraryId']);
    if (id.isEmpty || _logDraft == null) return;
    _logDraft!['v379HideAddedTitles'] = false;
    final existing = asList(_logDraft!['entries']).map(asMap).whereType<Map<String, dynamic>>()
        .where((e) => jsStr(e['libraryId']) == id).firstOrNull;
    if (existing != null) {
      existing['v369Collapsed'] = false;
      existing['v379QuickCollapsed'] = false;
      setState(() {});
      _saveDraft();
      _snack('The recommended title is already in this log.');
      return;
    }
    _quickAdd([id]);
  }

  Future<void> _submit() async {
    // Apply a number that is still being typed (fields apply when you leave them).
    FocusManager.instance.primaryFocus?.unfocus();
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    final task = _task, draft = _logDraft;
    final view = account.view;
    if (task == null || draft == null || view == null) return;
    final error = _editor(view)!.validate();
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final outcome = await account.submitRecommendation(task, draft);
      if (!mounted) return;
      if (!outcome.applied) {
        setState(() => _error = outcome.error ?? 'This log was already saved.');
        return;
      }
      _draftAt = DateTime.now().millisecondsSinceEpoch;
      setState(_closeLocal);
      final parts = <String>['Logged · +${fmtNumber(outcome.xp)} XP'];
      if (outcome.respected && outcome.respectXP > 0) parts.add('System respected +${fmtNumber(outcome.respectXP)}');
      if (outcome.completed.isNotEmpty) parts.add('Completed ${outcome.completed.join(', ')}');
      _snack(parts.join(' · '));
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  // ---- build -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final view = account.view;
    if (view == null) return const SizedBox.shrink();
    final state = view.state;
    final task = asMap(state['currentTask']);
    final active = state['sessionActive'] == true;
    final formOpen = _task != null && _logDraft != null;
    final progress = formOpen ? _taskProgress(view) : null;
    _reportPresence(view, task, formOpen);
    _publishDockExtras(formOpen);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Log'),
        actions: [SyncIndicator(account: account)],
      ),
      body: SafeArea(
        child: Stack(children: [
          // v565: the scroll area is the whole page (scrolling works anywhere),
          // and wide windows use two columns like the website's Dashboard.
          LayoutBuilder(builder: (context, box) {
            final bottom = progress == null ? 104.0 : 250.0;
            final settings = asMap(state['settings']) ?? const <String, dynamic>{};
            final top = <Widget>[
              if (account.lastRejection != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Material(
                    color: MF.bad.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(14),
                    child: ListTile(
                      leading: const Icon(Icons.error_outline_rounded, color: MF.bad),
                      title: Text(account.lastRejection!, style: const TextStyle(fontSize: 13)),
                      trailing: IconButton(icon: const Icon(Icons.close_rounded), onPressed: account.dismissRejection),
                    ),
                  ),
                ),
            ];
            final today = <Widget>[
              TodayCards(state: state),
              if (settings['mf565LogOnThisDay'] != false) OnThisDayCard(account: account, view: view),
            ];
            final narrow = box.maxWidth < 760;
            final main = <Widget>[
              ProgressCards(state: state, totalXp: account.totalXp),
              // Phones: the task stays on the first screen, Log any title right under it.
              if (!narrow) _logAnyBar(),
              if (!narrow) _consumingBar(view),
              if (formOpen)
                ..._form(view)
              else if (!active || task == null)
                _startCard(view)
              else
                _taskCard(view, task),
              if (narrow) _logAnyBar(),
              if (narrow) _consumingBar(view),
            ];
            final wide = box.maxWidth >= 1100;
            if (wide && formOpen) {
              return SingleChildScrollView(
                key: const ValueKey('log-form-wide'),
                padding: EdgeInsets.fromLTRB(24, 4, 24, bottom),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ...top,
                  ...today,
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      flex: 5,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        ProgressCards(state: state, totalXp: account.totalXp),
                        _logAnyBar(),
                        _consumingBar(view),
                        ..._form(view, part: 'left'),
                      ]),
                    ),
                    const SizedBox(width: 18),
                    Expanded(
                      flex: 6,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _form(view, part: 'right')),
                    ),
                  ]),
                ]),
              );
            }
            // One column, as wide as reads well, but scrollable across the whole page.
            final side = math.max(16.0, (box.maxWidth - (wide ? 1100 : 760)) / 2);
            return ListView(
              // Opening or closing a log starts at the top of the page.
              key: ValueKey('log-$formOpen'),
              padding: EdgeInsets.fromLTRB(side, 4, side, bottom),
              // Wider windows follow the website's Dashboard (Today on top);
              // phones put the task first and Today / On This Day below it.
              children: narrow ? [...top, ...main, ...today] : [...top, ...today, ...main],
            );
          }),
          if (progress != null)
            Positioned(
              left: 16,
              right: 88, // clear of the + button
              bottom: 16,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: TaskProgressCard(progress: progress, taskKey: jsStr(_task!['id'])),
                ),
              ),
            ),
        ]),
      ),
    );
  }

  /// v565: an always-visible way to log any title (Batch Log), during a session too.
  Widget _logAnyBar() => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Material(
          color: MF.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: MF.border)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
            child: Row(children: [
              const Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text('Log any title', style: TextStyle(fontWeight: FontWeight.w900)),
                  Text('Any title from your Library, any category, without changing your task.', style: TextStyle(fontSize: 12)),
                ]),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: () => showLogSheet(context, account),
                icon: const Icon(Icons.post_add_rounded),
                label: const Text('Log any title'),
              ),
            ]),
          ),
        ),
      );

  /// "Consuming…" — the title MediaFlow shows on Discord as the one you're
  /// watching, reading or playing now (7.0.0: from the source chosen in its
  /// menu, or one you choose; Clear goes back to Discord's normal status).
  Widget _consumingBar(AccountView view) {
    final config = DiscordPresence.instance.config.raw;
    final now = DateTime.now().millisecondsSinceEpoch;
    final pin = activePin(config, now);
    final id = consumingTitleId(config, _task, _logDraft, now);
    final t = id == null ? null : view.library.where((x) => x.id == id).firstOrNull;
    final chosen = t != null && pin?.titleId == t.id;
    final source = consumingSource(config);
    final sourceLabel = kConsumingSources.firstWhere((x) => x.$1 == source).$2;
    final discordOn = DiscordPresence.instance.enabled;
    final showPreview = DiscordPresence.supported && discordOn;
    final name = t == null
        ? ''
        : discordTitleName(t.raw, settings: asMap(view.state['settings']), config: config, consuming: true);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: MF.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: t == null ? MF.border : MF.accent)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 6, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Icon(Icons.play_circle_outline_rounded, color: t == null ? MF.textDim : MF.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(t == null ? 'Consuming…' : 'Consuming $name',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w900)),
                  Text(
                    t == null
                        ? (source == 'assigned' ? 'Choose a title to show on Discord.' : 'Nothing to show · source: ${sourceLabel.toLowerCase()}')
                        : chosen
                            ? 'Chosen by you · shown on Discord on all your devices.'
                            : 'Source: ${sourceLabel.toLowerCase()}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ]),
              ),
              // Discord on / off, right here.
              if (DiscordPresence.supported)
                ListenableBuilder(
                  listenable: DiscordPresence.instance,
                  builder: (context, _) => Tooltip(
                    message: DiscordPresence.instance.enabled ? 'Discord status on' : 'Discord status off',
                    child: Switch(
                      value: DiscordPresence.instance.enabled,
                      onChanged: (v) async {
                        await DiscordPresence.instance.setEnabled(v);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ),
              PopupMenuButton<String>(
                tooltip: 'Consuming options',
                icon: const Icon(Icons.more_vert_rounded),
                onSelected: (v) async {
                  if (v.startsWith('source:')) {
                    await setConsumingSource(account, v.substring(7));
                  } else if (v == 'pick') {
                    final ids = await pickLibraryTitles(context, view, title: 'What are you consuming?', single: true);
                    if (ids != null && ids.isNotEmpty && mounted) await showOnDiscord(context, account, ids.first);
                  } else if (v == 'pin' && t != null) {
                    await showOnDiscord(context, account, t.id);
                  } else if (v == 'name' && t != null) {
                    await pickDiscordName(context, account, t.raw);
                  } else if (v == 'clear') {
                    await clearConsuming(account, t?.id);
                  }
                  if (mounted) setState(() {});
                },
                itemBuilder: (c) => [
                  const PopupMenuItem(value: 'pick', child: Text('Choose a title…')),
                  if (t != null && !chosen) const PopupMenuItem(value: 'pin', child: Text('Pin this title')),
                  if (t != null) const PopupMenuItem(value: 'name', child: Text('Name on Discord…')),
                  if (t != null) const PopupMenuItem(value: 'clear', child: Text('Clear')),
                  const PopupMenuDivider(),
                  const PopupMenuItem(enabled: false, child: Text('Consuming shows', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800))),
                  for (final s in kConsumingSources)
                    CheckedPopupMenuItem(value: 'source:${s.$1}', checked: source == s.$1, child: Text(s.$2)),
                ],
              ),
            ]),
            if (t != null)
              Wrap(spacing: 8, children: [
                if (chosen)
                  TextButton.icon(onPressed: () => stopShowingOnDiscord(account), icon: const Icon(Icons.stop_rounded, size: 18), label: const Text('Stop'))
                else
                  TextButton.icon(onPressed: () => clearConsuming(account, t.id), icon: const Icon(Icons.clear_rounded, size: 18), label: const Text('Clear')),
                TextButton.icon(onPressed: () => pickDiscordName(context, account, t.raw), icon: const Icon(Icons.translate_rounded, size: 18), label: const Text('Name')),
              ]),
            // What Discord shows right now (the same preview as Settings → Discord).
            if (showPreview) ...[
              const SizedBox(height: 8),
              ListenableBuilder(
                listenable: DiscordPresence.instance,
                builder: (context, _) => DiscordActivityCard(activity: DiscordPresence.instance.effective(), empty: 'Nothing shown on Discord right now'),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  /// The website's floating Task Progress (hidden by its "Show Floating Task
  /// Progress" setting, or until a title from the task's category is added).
  TaskProgress? _taskProgress(AccountView view) {
    if (asMap(view.state['settings'])?['v405ShowFloatingTaskProgress'] == false) return null;
    final task = _task, draft = _logDraft;
    if (task == null || draft == null || view.state['sessionActive'] != true) return null;
    final cat = view.category(jsStr(task['categoryId']));
    final byId = memoFor(view, 'libraryById', () => {for (final t in view.library) t.id: t.raw});
    return taskProgress(
      task: task,
      logDraft: draft,
      libraryItem: (id) => byId[jsStr(id)],
      categoryName: cat.name,
      categoryType: jsStr(cat.raw['type']),
      unit: jsStr(task['unit']).isEmpty ? cat.unit : jsStr(task['unit']),
      category: cat.raw,
      // v565 settings, shared with the website.
      finish: jsStr(asMap(view.state['settings'])?['mf565TaskFinish']),
      over: jsStr(asMap(view.state['settings'])?['mf565TaskOver']),
      system: _systemProgress(view, task, draft, byId),
    );
  }

  // Website v583: the system's goal, cached until History, the system or the
  // task changes (it reads all of History).
  String _goalKey = '';
  Mf583Goal? _goal;

  SystemProgress? _systemProgress(AccountView view, Map<String, dynamic> task, Map<String, dynamic> draft, Map<String, Map<String, dynamic>> byId) {
    final settings = asMap(view.state['settings']) ?? const <String, dynamic>{};
    final sessions = asList(view.state['sessions']);
    final key = [
      identityHashCode(sessions),
      sessions.length,
      jsStr(task['categoryId']),
      jsStr(task['libraryId']),
      jsonEncode([settings['mf582System'], settings['mf582BalancedMinutes'], settings['mf582BalanceWindow'], settings['mf582CategoryGroups'], settings['mf587Since']]),
      // 12.2.2: category and title settings change the goal too (minutes per
      // unit, runtime, which categories MediaFlow uses).
      jsonEncode(view.state['categories']),
      jsonEncode(byId[jsStr(task['libraryId'])]?['mf565SecondsPerUnit']),
      jsonEncode(byId[jsStr(task['libraryId'])]?['mf565Unit']),
    ].join('|');
    if (key != _goalKey) {
      _goalKey = key;
      _goal = Recommender(view.state, now: DateTime.now().millisecondsSinceEpoch).mf583Goal(task);
    }
    final g = _goal;
    if (g == null) return null;
    // 12.2.2: every title in the open log counts, by category — logging your
    // most-consumed category raises the bar, logging this one closes the gap.
    final itemized = draft['v369Interface'] == 'itemized';
    final byCategory = <String, double>{};
    for (final raw in asList(draft['entries'])) {
      final e = asMap(raw);
      final item = e == null ? null : byId[jsStr(e['libraryId'])];
      if (e == null || item == null) continue;
      var m = jsNum(e['minutes']);
      if (!(m > 0)) {
        final qty = itemized ? asList(e['v369Units']).length.toDouble() : jsNum(e['qty']);
        m = qty * titleSecondsPerUnit(item, view.category(jsStr(item['categoryId'])).raw) / 60;
      }
      if (m > 0 && m.isFinite) byCategory[jsStr(item['categoryId'])] = (byCategory[jsStr(item['categoryId'])] ?? 0) + m;
    }
    final live = Mf582Systems.mf586Live(g, byCategory);
    return SystemProgress(
      catchup: g.catchup,
      name: g.name,
      units: g.units,
      have: live.have,
      target: live.target,
      minutes: g.minutes,
      draftMinutes: live.own,
    );
  }

  // ---- MediaFlow Recommends ---------------------------------------------------

  Widget _panel({required List<Widget> children, EdgeInsets padding = const EdgeInsets.all(18)}) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Material(
          color: MF.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: MF.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: padding,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ),
      );

  Widget _startCard(AccountView view) {
    final respect = normalizeRespectState(view.state['respectState']);
    return _panel(children: [
      Row(children: [
        Icon(Icons.auto_awesome_rounded, color: MF.accent),
        SizedBox(width: 10),
        Text('MediaFlow Recommends', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: MF.accent)),
      ]),
      const SizedBox(height: 14),
      const Text('Start a session', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
      const SizedBox(height: 6),
      Text('MediaFlow will hand you one category at a time — you pick the titles.',
          style: TextStyle(color: MF.textDim)),
      const SizedBox(height: 14),
      _streaks(respect),
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: _busy ? null : () => _action(TaskAction.start),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('Start session', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: () => showLogSheet(context, account),
        icon: const Icon(Icons.playlist_add_rounded),
        label: const Text('Log any title instead'),
      ),
    ]);
  }

  /// While logging: why this was recommended (or rerolled), the no-skip and
  /// first-pick streaks, and whether this log still follows the task, live.
  List<Widget> _whyAndStreaks(AccountView view, LogDraftEditor ed, Map<String, dynamic> task) {
    final reasons = asList(task['reasons']).map(jsStr).where((x) => x.isNotEmpty).toList();
    final respect = normalizeRespectState(view.state['respectState']);
    final byId = memoFor(view, 'libraryById', () => {for (final t in view.library) t.id: t.raw});
    final p = respectPreview(view.state, task, ed.entries.map((e) => e).toList(), (id) => byId[jsStr(id)], itemized: ed.itemized);
    final open = AppPrefs.instance.get<bool>('logReasonsOpen', MediaQuery.sizeOf(context).width > 520);
    return [
      if (reasons.isNotEmpty) ...[
        const SizedBox(height: 10),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => AppPrefs.instance.set('logReasonsOpen', !open)),
          child: Row(children: [
            Icon(Icons.lightbulb_outline_rounded, size: 16, color: MF.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(open ? 'Why this' : 'Why this · ${reasons.first}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
            ),
            Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: MF.textDim),
          ]),
        ),
        if (open)
          for (final r in reasons)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 6), child: Icon(Icons.circle, size: 6, color: MF.accent)),
                const SizedBox(width: 8),
                Expanded(child: Text(r, style: TextStyle(color: MF.textDim, fontSize: 13))),
              ]),
            ),
      ],
      const SizedBox(height: 10),
      _streaks(respect),
      const SizedBox(height: 6),
      if (p.following && p.bonus > 0)
        Text(
          '✓ Following it · +${fmtNumber(p.bonus)} XP System Respect'
          '${p.withTitle > p.bonus ? ' (add the recommended title for +${fmtNumber(p.withTitle)})' : ''}',
          style: const TextStyle(color: MF.good, fontSize: 12, fontWeight: FontWeight.w700),
        )
      else if (p.withTitle > 0)
        Text('Log ${view.category(jsStr(task['categoryId'])).name} to keep the +${fmtNumber(p.withTitle)} XP System Respect bonus and your streaks',
            style: TextStyle(color: MF.warn, fontSize: 12, fontWeight: FontWeight.w700)),
    ];
  }

  Widget _streaks(Map<String, dynamic> respect) {
    Widget chip(IconData icon, String label) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: MF.raised, borderRadius: BorderRadius.circular(20)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: MF.accent),
            const SizedBox(width: 6),
            Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          ]),
        );
    return Wrap(spacing: 8, runSpacing: 8, children: [
      chip(Icons.local_fire_department_rounded, 'No-skip streak ${respect['noSkipStreak']}'),
      chip(Icons.bolt_rounded, 'First-pick streak ${respect['noRerollStreak']}'),
    ]);
  }

  /// System Respect XP for following this task now (`v180CalculateRespectAward`).
  double _respectPreview(Map<String, dynamic> state, Map<String, dynamic> task) {
    final st = normalizeRespectState(state['respectState']);
    final cfg = normalizeRespectConfig(asMap(state['settings'])?['systemRespectXP']);
    final noSkip = jsNum(st['noSkipStreak']) + 1;
    final noReroll = jsNum(st['currentRerolls']) > 0 ? 0 : jsNum(st['noRerollStreak']) + 1;
    final r = Recommender(state, now: DateTime.now().millisecondsSinceEpoch);
    var base = jsNum(cfg['categoryBaseXP']);
    if (r.exactTitles && jsTruthy(task['libraryId'])) base += jsNum(cfg['exactTitleBaseXP']);
    final m = respectMultipliers(cfg, noSkip, noReroll);
    return jsRound(base * m.noSkip * m.noReroll);
  }

  Widget _taskCard(AccountView view, Map<String, dynamic> task) {
    final cat = view.category(jsStr(task['categoryId']));
    final low = jsNum(task['low']), high = jsNum(task['high']);
    final unit = jsStr(task['unit']).isEmpty ? cat.unit : jsStr(task['unit']);
    final amount = low == high ? '${_num(low)} ${_units(unit, low)}' : '${_num(low)}–${_num(high)} ${_units(unit, high)}';
    final respect = normalizeRespectState(view.state['respectState']);
    final title = _recommendedTitle(view, task);
    final inLibrary = title != null && view.library.any((t) => identical(t.raw, title.raw));
    final exact = Recommender(view.state, now: DateTime.now().millisecondsSinceEpoch).exactTitles;
    final reasons = asList(task['reasons']).map(jsStr).where((x) => x.isNotEmpty).toList();
    final rerolls = titleRerollCount(task);
    final bonus = _respectPreview(view.state, task);
    return _panel(children: [
      Row(children: [
        Icon(Icons.auto_awesome_rounded, color: MF.accent, size: 18),
        SizedBox(width: 8),
        Text('MediaFlow Recommends', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: MF.accent)),
      ]),
      const SizedBox(height: 14),
      Row(children: [
        CategoryBadge(cat, size: 48),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(cat.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
            const SizedBox(height: 2),
            Text.rich(TextSpan(children: [
              TextSpan(text: 'Consume ', style: TextStyle(color: MF.textDim)),
              TextSpan(text: amount, style: const TextStyle(fontWeight: FontWeight.w800)),
            ])),
          ]),
        ),
      ]),
      if (title != null) ...[
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: MF.raised, borderRadius: BorderRadius.circular(14)),
          child: Row(children: [
            _openable(title.id, Cover(title: title, category: cat, width: 44)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Recommended title', style: TextStyle(fontSize: 11, color: MF.textDim, fontWeight: FontWeight.w700)),
                Text(title.title,
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
                if (inLibrary) Text(progressText(title, cat), style: TextStyle(color: MF.textDim, fontSize: 12)),
                if (externalRatingsLine(title.raw) case final ext when ext.isNotEmpty)
                  Text(ext, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: MF.textDim, fontSize: 11.5)),
              ]),
            ),
          ]),
        ),
        if (exact) ...[
          const SizedBox(height: 8),
          _rerollRow(rerolls),
        ],
      ],
      if (reasons.isNotEmpty) ...[
        const SizedBox(height: 14),
        for (final r in reasons)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: EdgeInsets.only(top: 6), child: Icon(Icons.circle, size: 6, color: MF.accent)),
              const SizedBox(width: 8),
              Expanded(child: Text(r, style: TextStyle(color: MF.textDim, fontSize: 13))),
            ]),
          ),
      ],
      const SizedBox(height: 14),
      _streaks(respect),
      if (bonus > 0) ...[
        const SizedBox(height: 8),
        Text('Follow it for a System Respect bonus of +${fmtNumber(bonus)} XP',
            style: const TextStyle(color: MF.good, fontSize: 12, fontWeight: FontWeight.w700)),
      ],
      // Website v580: task goal XP.
      if (GoalXPConfig.of(asMap(view.state['settings'])) case final g when g.enabled && g.min + g.max + g.perExtra > 0) ...[
        const SizedBox(height: 4),
        Text(
            'Goal XP: reach ${_num(low)} for +${g.min} · ${_num(high)} for +${g.max} more'
            '${g.perExtra > 0 && g.extraCap > 0 ? ' · +${g.perExtra} each past it (up to +${g.extraCap})' : ''}',
            style: const TextStyle(color: MF.good, fontSize: 12, fontWeight: FontWeight.w700)),
      ],
      const SizedBox(height: 16),
      FilledButton.icon(
        onPressed: _busy ? null : () => _openForm(task),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: const Icon(Icons.check_rounded),
        label: const Text('Log & Complete', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: _busy ? null : () => _action(TaskAction.reroll),
        icon: const Icon(Icons.shuffle_rounded),
        label: const Text('Give me something else'),
      ),
      const SizedBox(height: 4),
      Row(children: [
        Expanded(
          child: TextButton(
            onPressed: _busy ? null : () => _confirm('Skip this task?', 'Skipping breaks your no-skip and first-pick streaks.', 'Skip', () => _action(TaskAction.skip)),
            child: const Text('Skip'),
          ),
        ),
        Expanded(
          child: TextButton(
            onPressed: _busy ? null : () => _action(TaskAction.end),
            child: const Text('End session'),
          ),
        ),
      ]),
    ]);
  }

  /// The task's recommended title; a stand-in (showing the category icon) when
  /// it is no longer in the Library.
  LibraryTitle? _recommendedTitle(AccountView view, Map<String, dynamic> task) {
    final id = jsStr(task['libraryId']);
    if (id.isNotEmpty) {
      final found = view.library.where((t) => t.id == id).firstOrNull;
      if (found != null) return found;
    }
    final name = cleanTitle(task['title']);
    if (name.isEmpty) return null;
    final shown = view.shownName(name);
    return LibraryTitle({'id': id, 'title': name, 'categoryId': task['categoryId']}, shown == name ? null : shown);
  }

  bool _exactTitles(AccountView view) => jsTruthy(asMap(view.state['settings'])?['exactTitleRecommendations']);

  /// "Reroll title" (as many times as you like, like the website — it never
  /// touches the streaks) and the "Current rerolls" history.
  Widget _rerollRow(int rerolls) {
    return Wrap(spacing: 8, runSpacing: 4, children: [
      OutlinedButton.icon(
        onPressed: _busy ? null : () => _action(TaskAction.rerollTitle),
        icon: const Icon(Icons.casino_outlined, size: 18),
        label: const Text('Reroll title'),
      ),
      TextButton.icon(
        onPressed: () => showRerollHistory(context, account),
        icon: const Icon(Icons.history_rounded, size: 18),
        label: Text(rerolls > 0 ? 'Rerolls ($rerolls)' : 'Rerolls'),
      ),
    ]);
  }

  Future<void> _confirm(String title, String body, String yes, VoidCallback action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ],
      ),
    );
    if (ok == true) action();
  }

  // ---- the logging form -------------------------------------------------------------

  bool get _workspaceCollapsed => asMap(account.view?.state['settings'])?['v419LoggingCollapsed'] == true;

  /// [part]: 'all', or for two columns 'left' (task, notes, XP, save) and
  /// 'right' (Logging Library and Workspace).
  List<Widget> _form(AccountView view, {String part = 'all'}) {
    final ed = _editor(view)!;
    final task = _task!;
    final cat = view.category(jsStr(task['categoryId']));
    final unit = jsStr(task['unit']).isEmpty ? cat.unit : jsStr(task['unit']);
    final entries = ed.entries;
    final collapsed = _workspaceCollapsed;
    // The website's count: Advanced units, or each Quick title's amount.
    final staged = entries.fold<double>(
        0, (n, e) => n + (e['v369Units'] is List ? (e['v369Units'] as List).length.toDouble() : (jsNum(e['qty']) > 0 ? jsNum(e['qty']).floorToDouble() : 0.0)));
    if (part == 'right') {
      return [
        _libraryPanel(view, ed),
        _workspaceBar(entries.length, staged, collapsed),
        if (!collapsed) _titlesPanel(view, ed, unit),
      ];
    }
    if (part == 'left') {
      return [
        _formHeader(view, ed, task, cat, unit),
        if (!collapsed) ...[_notesPanel(view, ed, unit), _xpCard()],
        _savePanel(collapsed),
      ];
    }
    return [
      _formHeader(view, ed, task, cat, unit),
      _libraryPanel(view, ed),
      _workspaceBar(entries.length, staged, collapsed),
      if (!collapsed) ...[
        _titlesPanel(view, ed, unit),
        _notesPanel(view, ed, unit),
        _xpCard(),
      ],
      _savePanel(collapsed),
    ];
  }

  Widget _notesPanel(AccountView view, LogDraftEditor ed, String unit) => _panel(children: [
          _summary(view, ed, unit),
          const SizedBox(height: 12),
          TextField(
            controller: _note,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Anything else to note? (optional)', hintText: 'e.g. binged the season finale'),
            onChanged: (v) {
              _logDraft!['note'] = v;
              _noteTimer?.cancel();
              _noteTimer = Timer(const Duration(milliseconds: 700), _saveDraft);
            },
          ),
        ]);

  /// The recommendation (its own cover), the Quick / Advanced switch and the Quick mode.
  Widget _formHeader(AccountView view, LogDraftEditor ed, Map<String, dynamic> task, Category cat, String unit) {
    final low = jsNum(task['low']), high = jsNum(task['high']);
    final amount = low == high ? '${_num(low)} ${_units(unit, low)}' : '${_num(low)}–${_num(high)} ${_units(unit, high)}';
    final title = _recommendedTitle(view, task);
    final added = title != null && ed.addedIds.contains(title.id);
    return _panel(padding: const EdgeInsets.fromLTRB(16, 14, 16, 14), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (title != null) _openable(title.id, Cover(title: title, category: cat, width: 52)) else CategoryBadge(cat, size: 44),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (title != null) ...[
              Text('RECOMMENDED TITLE',
                  style: TextStyle(color: MF.accent, fontSize: 11, fontWeight: FontWeight.w900, letterSpacing: 0.6)),
              const SizedBox(height: 2),
              Text(title.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
              const SizedBox(height: 2),
              Text('${cat.name} · Consume $amount', style: TextStyle(color: MF.textDim, fontSize: 13)),
              if (nextPartText(title.raw, cat.raw) case final next when next.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Next: $next', style: TextStyle(color: MF.accent, fontSize: 12.5, fontWeight: FontWeight.w800)),
                ),
            ] else ...[
              Text(cat.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
              Text('Consume $amount', style: TextStyle(color: MF.textDim, fontSize: 13)),
            ],
          ]),
        ),
      ]),
      if (title != null && _exactTitles(view)) ...[
        const SizedBox(height: 8),
        _rerollRow(titleRerollCount(task)),
      ],
      ..._whyAndStreaks(view, ed, task),
      if (title != null) ...[
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: added
              ? OutlinedButton.icon(
                  onPressed: _addRecommended,
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: const Text('Added · show it'),
                )
              : FilledButton.tonalIcon(
                  onPressed: _addRecommended,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add recommended title'),
                ),
        ),
      ],
      const SizedBox(height: 14),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'quick', label: Text('Quick'), icon: Icon(Icons.flash_on_rounded)),
          ButtonSegment(value: 'itemized', label: Text('Advanced'), icon: Icon(Icons.format_list_numbered_rounded)),
        ],
        selected: {ed.itemized ? 'itemized' : 'quick'},
        onSelectionChanged: (s) => _edit((e) => e.switchInterface(s.first)),
      ),
      if (!ed.itemized) ...[
        const SizedBox(height: 10),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'progress', label: Text('Progress reached')),
            ButtonSegment(value: 'amount', label: Text('Amount consumed')),
          ],
          selected: {ed.mode},
          onSelectionChanged: (s) => _edit((e) {
            e.setMode(s.first);
            return null;
          }),
        ),
      ],
    ]);
  }

  // ---- Logging Library ---------------------------------------------------------------

  Widget _library(AccountView view, LogDraftEditor ed, {bool scrollable = false, VoidCallback? changed}) {
    return LoggingLibrary(
      key: ValueKey('library-$_formGen-$scrollable'),
      view: view,
      draft: _logDraft!,
      picker: _picker,
      scrollable: scrollable,
      onPicker: (p) {
        _picker = p;
        _saveDraft(xp: false);
        changed?.call();
      },
      onAdd: (ids) {
        final n = _quickAdd(ids);
        changed?.call();
        return n;
      },
      onAddNew: ed.itemized
          ? null
          : (t) {
              _addNewTitle(t);
              changed?.call();
            },
      onOpenTitle: (id) => openTitle(context, account, id),
      recommendedId: jsStr(_task?['libraryId']).isEmpty ? null : jsStr(_task!['libraryId']),
      onAddRecommended: () {
        _addRecommended();
        changed?.call();
      },
      onPageSize: (n) => account.setSetting(['v175PageSizes', 'loggingLibrary'], n, xp: false),
    );
  }

  Widget _libraryPanel(AccountView view, LogDraftEditor ed) {
    return _panel(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.local_library_rounded, color: MF.accent),
        title: const Text('Logging Library', style: TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Text('Search, filter and add titles from your Library', style: TextStyle(color: MF.textDim, fontSize: 12)),
        trailing: Icon(_picker.open ? Icons.expand_less_rounded : Icons.expand_more_rounded),
        onTap: () {
          setState(() => _picker.open = !_picker.open);
          _saveDraft(xp: false);
        },
      ),
      if (_picker.open) ...[
        _library(view, ed),
        const SizedBox(height: 8),
      ],
    ]);
  }

  /// The "+" button's Add titles: the same Logging Library in a sheet.
  Future<void> _openLibrarySheet() async {
    if (_logDraft == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: MF.surface,
      builder: (c) => SizedBox(
        height: MediaQuery.sizeOf(c).height * 0.9,
        child: LiveBuilder(
          listenable: account,
          builder: (c, _) => StatefulBuilder(builder: (c, set) {
            final view = account.view;
            final ed = view == null ? null : _editor(view);
            if (view == null || ed == null) {
              return Center(child: Text('Logging was closed.', style: TextStyle(color: MF.textDim)));
            }
            final n = ed.entries.length;
            return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('Add titles', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                      Text('$n title${n == 1 ? '' : 's'} in this log', style: TextStyle(color: MF.textDim, fontSize: 12)),
                    ]),
                  ),
                  FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Done')),
                ]),
              ),
              Expanded(child: _library(view, ed, scrollable: true, changed: () => set(() {}))),
            ]);
          }),
        ),
      ),
    );
  }

  // ---- Logging Workspace -------------------------------------------------------------

  Widget _workspaceBar(int titles, double units, bool collapsed) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: MF.raised,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: MF.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => account.setSetting(['v419LoggingCollapsed'], !collapsed, xp: false),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            // Phones: shorter labels so the title keeps its room.
            child: LayoutBuilder(builder: (context, box) {
              final compact = box.maxWidth < 420;
              return Row(children: [
              Icon(Icons.space_dashboard_rounded, color: MF.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Logging Workspace', style: TextStyle(fontWeight: FontWeight.w800)),
                  Text(
                    '$titles title${titles == 1 ? '' : 's'} · ${fmtNumber(units)} unit${units == 1 ? '' : 's'} staged',
                    style: TextStyle(color: MF.textDim, fontSize: 12),
                  ),
                ]),
              ),
              // v565: a clear way to add titles to this log.
              PopupMenuButton<String>(
                tooltip: 'Add a title to this log',
                onSelected: (v) => v == 'library' ? _openLibrarySheet() : _createAndAdd(),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'library', child: ListTile(leading: Icon(Icons.video_library_rounded), title: Text('From your Library'))),
                  PopupMenuItem(value: 'new', child: ListTile(leading: Icon(Icons.library_add_rounded), title: Text('Create a new title'))),
                ],
                child: Container(
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(color: MF.accent, borderRadius: BorderRadius.circular(999)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.add_rounded, size: 18, color: Colors.black87),
                    const SizedBox(width: 4),
                    Text(compact ? 'Add' : 'Add title', style: const TextStyle(fontWeight: FontWeight.w800, color: Colors.black87)),
                  ]),
                ),
              ),
              if (!compact) Text(collapsed ? 'Expand' : 'Collapse', style: TextStyle(color: MF.textDim, fontSize: 13)),
              Icon(collapsed ? Icons.expand_more_rounded : Icons.expand_less_rounded, color: MF.textDim),
            ]);
            }),
          ),
        ),
      ),
    );
  }

  Widget _titlesPanel(AccountView view, LogDraftEditor ed, String unit) {
    final draft = _logDraft!;
    final entries = ed.entries;
    final hidden = draft['v379HideAddedTitles'] == true;
    final order = entries.isEmpty ? const <int>[] : orderedEntries(draft, view.state);
    final sort = entries.isEmpty ? 'logAdded' : jsStr(orderState(draft)['sort']);
    final dir = entries.isEmpty ? 'desc' : jsStr(orderState(draft)['dir']);
    return _panel(children: [
      Row(children: [
        const Expanded(child: Text('Titles', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
        if (entries.isNotEmpty)
          TextButton.icon(
            onPressed: () {
              draft['v379HideAddedTitles'] = !hidden;
              setState(() {});
              _saveDraft(xp: false);
            },
            icon: Icon(hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 18),
            label: Text(hidden ? 'Show Added Titles' : 'Hide Added Titles'),
          ),
      ]),
      if (entries.isEmpty) ...[
        const SizedBox(height: 4),
        Text(
          ed.itemized
              ? 'No titles yet. Add titles from the Logging Library, then log each unit.'
              : 'No titles yet. Add titles from the Logging Library, or type a new title in its search.',
          style: TextStyle(color: MF.textDim),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _openLibrarySheet,
            icon: const Icon(Icons.library_add_rounded),
            label: const Text('Add titles'),
          ),
        ),
      ] else if (hidden) ...[
        const SizedBox(height: 4),
        Text('${entries.length} added title${entries.length == 1 ? '' : 's'} hidden.', style: TextStyle(color: MF.textDim)),
      ] else ...[
        const SizedBox(height: 6),
        // "Arrange your session" (v373).
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          CompactDropdown<String>(
            value: sort,
            items: kArrangeSorts,
            onChanged: (v) {
              setArrangeSort(draft, view.state, v);
              setState(() {});
              _saveDraft(xp: false);
            },
          ),
          if (sort != 'custom' && sort != 'random')
            ActionChip(
              avatar: Icon(dir == 'asc' ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 16),
              label: Text(dir == 'asc' ? 'Ascending' : 'Descending'),
              onPressed: () {
                toggleArrangeDirection(draft);
                setState(() {});
                _saveDraft(xp: false);
              },
            ),
          ActionChip(
            avatar: const Icon(Icons.shuffle_rounded, size: 16),
            label: const Text('Reshuffle'),
            onPressed: () {
              reshuffle(draft, DateTime.now().millisecondsSinceEpoch);
              setState(() {});
              _saveDraft(xp: false);
            },
          ),
          TextButton.icon(
            onPressed: () => _confirm(
              'Clear all added titles?',
              'Remove ${entries.length} added title${entries.length == 1 ? '' : 's'} and all their unsaved logging entries? '
                  'Saved Library data, History and XP will not be changed. This cannot be undone.',
              'Clear titles',
              () {
                var n = 0;
                _edit((x) {
                  n = x.clearAll();
                  return null;
                });
                _snack('$n added title${n == 1 ? '' : 's'} cleared.');
              },
            ),
            icon: const Icon(Icons.clear_all_rounded, size: 18, color: MF.bad),
            label: const Text('Clear all titles', style: TextStyle(color: MF.bad)),
          ),
        ]),
        const SizedBox(height: 10),
        for (var p = 0; p < order.length; p++)
          ed.itemized
              ? _unitEntry(view, ed, order[p], entries[order[p]], p, order.length)
              : _quickEntry(view, ed, order[p], entries[order[p]], p, order.length),
      ],
      if (!ed.itemized && ed.mode == 'amount' && entries.isEmpty) ...[
        const SizedBox(height: 10),
        Text('Or log just an amount for this category:', style: TextStyle(color: MF.textDim, fontSize: 12)),
        const SizedBox(height: 6),
        _numberField(
          label: 'How many ${_units(unit, 2)}',
          value: _plain(_logDraft!['amount']),
          onChanged: (v) {
            _logDraft!['amount'] = jsOut(v);
            _saveDraft();
          },
        ),
      ],
    ]);
  }

  /// Move up / down / top / bottom (switches the arrangement to Custom order) and Remove.
  Widget _entryMenu(AccountView view, int index, int pos, int count, String title) {
    void move(int target) {
      moveEntry(_logDraft!, view.state, index, target);
      setState(() {});
      _saveDraft(xp: false);
    }

    return PopupMenuButton<String>(
      tooltip: 'More',
      onSelected: (v) {
        switch (v) {
          case 'top':
            move(0);
          case 'up':
            move(pos - 1);
          case 'down':
            move(pos + 1);
          case 'bottom':
            move(count - 1);
          case 'remove':
            _edit((x) {
              x.removeEntry(index);
              return null;
            });
        }
      },
      itemBuilder: (_) => [
        if (pos > 0) const PopupMenuItem(value: 'top', child: Text('Move to top')),
        if (pos > 0) const PopupMenuItem(value: 'up', child: Text('Move up')),
        if (pos < count - 1) const PopupMenuItem(value: 'down', child: Text('Move down')),
        if (pos < count - 1) const PopupMenuItem(value: 'bottom', child: Text('Move to bottom')),
        PopupMenuItem(value: 'remove', child: Text('Remove $title', maxLines: 1, overflow: TextOverflow.ellipsis)),
      ],
    );
  }

  /// A cover for an added title (a stand-in tile for a typed new title).
  /// v565: tapping it opens the title's details (with Edit).
  Widget _entryCover(AccountView view, Map<String, dynamic>? item, Map<String, dynamic> e, Category cat, double width) {
    final title = item != null
        ? (view.library.where((t) => t.id == jsStr(item['id'])).firstOrNull ?? LibraryTitle(item))
        : LibraryTitle(<String, dynamic>{'title': e['title'], 'categoryId': cat.id});
    final cover = Cover(title: title, category: cat, width: width);
    return item == null ? cover : _openable(jsStr(item['id']), cover);
  }

  /// Opens Title Details over the Log page; the unsaved log stays as it is.
  Widget _openable(String id, Widget child) => id.isEmpty
      ? child
      : Tooltip(
          message: 'View or edit this title',
          child: InkWell(borderRadius: BorderRadius.circular(8), onTap: () => openTitle(context, account, id), child: child),
        );

  /// "+ Add title → Create a new title": the title editor, then into this log.
  Future<void> _createAndAdd() async {
    final before = {for (final t in account.view?.library ?? const <LibraryTitle>[]) t.id};
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => TitleEditor(account: account, initialCategory: jsStr(_task?['categoryId']).isEmpty ? null : jsStr(_task!['categoryId'])),
    ));
    if (!mounted) return;
    final created = (account.view?.library ?? const <LibraryTitle>[]).where((t) => !before.contains(t.id)).map((t) => t.id).toList();
    if (created.isEmpty) return;
    final n = _quickAdd(created);
    if (n > 0 && mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('New title added to this log')));
  }

  Widget _collapseButton(bool collapsed, VoidCallback onTap) => IconButton(
        tooltip: collapsed ? 'Expand' : 'Collapse',
        visualDensity: VisualDensity.compact,
        icon: Icon(collapsed ? Icons.unfold_more_rounded : Icons.unfold_less_rounded),
        onPressed: onTap,
      );

  void _toggleFlag(Map<String, dynamic> e, String key) {
    final collapsing = key == 'v379QuickCollapsed' || key == 'v369Collapsed';
    final now = collapsing ? _isCollapsed(e, key) : e[key] == true;
    e[key] = !now;
    setState(() {});
    _saveDraft(xp: false);
    if (collapsing) _rememberCollapsed(e, !now);
  }

  // ---- website v582: Logging remembers which titles were collapsed -------------------
  Map<String, dynamic> get _collapsedMap => asMap(asMap(account.view?.state['settings'])?['mf582CollapsedLogs']) ?? const {};

  /// The entry's own flag while it has one; else what was remembered for its title.
  bool _isCollapsed(Map<String, dynamic> e, String key) {
    final own = e[key];
    if (own is bool) return own;
    return _collapsedMap[jsStr(e['libraryId'])] == true;
  }

  void _rememberCollapsed(Map<String, dynamic> e, bool collapsed) {
    final id = jsStr(e['libraryId']);
    if (id.isEmpty || (_collapsedMap[id] == true) == collapsed) return;
    final map = Map<String, dynamic>.from(_collapsedMap);
    if (collapsed) {
      map[id] = true;
    } else {
      map.remove(id);
    }
    account.setSetting(['mf582CollapsedLogs'], map, xp: false);
  }

  Widget _summary(AccountView view, LogDraftEditor ed, String unit) {
    final amount = ed.entries.isEmpty ? jsNum(_logDraft!['amount']) : ed.entries.fold<double>(0, (s, e) => s + jsNum(e['qty']));
    final minutes = jsNum(_logDraft!['minutes']);
    final derived = ed.itemized || ed.mode == 'progress';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('This log', style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w700)),
            Text('${fmtNumber(amount)} ${_units(unit, amount)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          ]),
        ),
        if (derived)
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('Time', style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w700)),
            Text(ed.itemized ? _hms(jsNum(_logDraft!['v369DurationSeconds'])) : fmtMinutes(minutes),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          ]),
      ]),
      if (!derived) ...[
        const SizedBox(height: 10),
        _numberField(
          label: 'Minutes spent',
          value: _plain(minutes),
          onChanged: (v) {
            _logDraft!['minutes'] = jsOut(v);
            _saveDraft();
          },
        ),
      ],
    ]);
  }

  Widget _numberField({required String label, required String value, required ValueChanged<double> onChanged, String? helper}) {
    return TextFormField(
      key: ValueKey('$label|$_formGen'),
      initialValue: value,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      decoration: InputDecoration(labelText: label, helperText: helper),
      onChanged: (t) => onChanged(double.tryParse(t.replaceAll(',', '.')) ?? 0),
    );
  }

  // ---- XP for this log ----------------------------------------------------------------

  Widget _xpRow(String label, num xp, {bool strong = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(color: strong ? null : MF.textDim, fontWeight: strong ? FontWeight.w800 : null))),
          Text('+${fmtNumber(jsRound(xp.toDouble()))} XP', style: const TextStyle(fontWeight: FontWeight.w800)),
        ]),
      );

  Widget _xpCard() {
    final xp = _xp;
    final attention = xp?.error;
    return _panel(children: [
      Row(children: [
        Icon(Icons.bolt_rounded, color: MF.accent),
        const SizedBox(width: 8),
        const Expanded(child: Text('XP for this log', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
        if (_xpBusy) ...[
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
        ],
        Text(xp == null || attention != null ? '—' : '+${fmtNumber(xp.total)} XP',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: MF.accent)),
      ]),
      if (xp == null)
        Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Calculating…', style: TextStyle(color: MF.textDim, fontSize: 13)),
        )
      else if (attention != null) ...[
        const SizedBox(height: 8),
        const Text('Draft needs attention', style: TextStyle(color: MF.bad, fontWeight: FontWeight.w800)),
        Text(attention, style: TextStyle(color: MF.textDim, fontSize: 13)),
      ] else if (!xp.eligible)
        Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('Add titles and what you consumed to see the XP this log earns.', style: TextStyle(color: MF.textDim, fontSize: 13)),
        )
      else ...[
        const SizedBox(height: 4),
        Text(
          '${xp.respected ? 'Recommended category respected' : 'Recommendation not followed'}'
          ' · Day ${fmtNumber(xp.streakDay)} ×${fmtNumber(xp.dayMultiplier)}',
          style: TextStyle(color: xp.respected ? MF.good : MF.textDim, fontSize: 13, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        _xpRow('Consumption', xp.consumption),
        _xpRow('System Respect', xp.respect),
        _xpRow('Day-streak bonus', xp.streakBonus),
        for (final e in xp.extras) _xpRow(jsStr(e['label']), jsNum(e['xp'])),
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 6),
            title: const Text('Full breakdown', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            children: [
              for (final c in xp.categories)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${jsStr(c['name'])}${jsStr(c['status']).isEmpty ? '' : ' · ${_cap(jsStr(c['status']))}'}',
                            style: const TextStyle(fontWeight: FontWeight.w700)),
                        Text(
                          '${fmtNumber(jsNum(c['amount']))} ${_units(jsStr(c['unit']), jsNum(c['amount']))}'
                          ' · ${fmtMinutes(jsNum(c['minutes']))}'
                          ' · ${fmtNumber(jsRound(jsNum(c['base'])))} × ${fmtNumber(jsNum(c['rotation']))}',
                          style: TextStyle(color: MF.textDim, fontSize: 12),
                        ),
                      ]),
                    ),
                    Text('+${fmtNumber(jsRound(jsNum(c['xp'])))}', style: const TextStyle(fontWeight: FontWeight.w700)),
                  ]),
                ),
              if (xp.respectDetails.isNotEmpty) ...[
                const Divider(),
                _detail('Recommended category XP', xp.respectDetails['categoryXP']),
                _detail('Recommended title XP', xp.respectDetails['titleXP']),
                _detail('Recommended titles matched', '${_num(xp.respectDetails['matched'])} of ${_num(xp.respectDetails['slots'])}'),
                _detail('No-skip streak', '${_num(xp.respectDetails['noSkip'])} · ×${_num(xp.respectDetails['noSkipMultiplier'])}'),
                _detail('No-reroll streak', '${_num(xp.respectDetails['noReroll'])} · ×${_num(xp.respectDetails['noRerollMultiplier'])}'),
              ],
              if (xp.rawTotal > 0) _detail('Before day-streak multiplier', '${fmtNumber(jsRound(xp.rawTotal.toDouble()))} XP'),
            ],
          ),
        ),
      ],
    ]);
  }

  Widget _detail(String label, Object? value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          Expanded(child: Text(label, style: TextStyle(color: MF.textDim, fontSize: 12))),
          Text(value is num ? fmtNumber(jsRound(value.toDouble())) : '$value', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ]),
      );

  Widget _savePanel(bool collapsed) {
    final xp = _xp;
    return _panel(children: [
      if (collapsed && xp != null && xp.error == null && xp.eligible)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text('XP for this log: +${fmtNumber(xp.total)} XP',
              textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w800, color: MF.accent)),
        ),
      if (_error != null) ...[
        Text(_error!, style: const TextStyle(color: MF.bad)),
        const SizedBox(height: 10),
      ],
      FilledButton(
        onPressed: _busy ? null : _submit,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        child: _busy
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
            : const Text('Save & get next task', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
      ),
      const SizedBox(height: 6),
      TextButton(
        onPressed: _busy ? null : () => _confirm('Discard this log?', 'The draft is removed here and on the website.', 'Discard', _closeForm),
        child: const Text('Cancel'),
      ),
      Text('Your draft is saved to your account as you go — open it on the website to continue there.',
          textAlign: TextAlign.center, style: TextStyle(color: MF.textDim, fontSize: 12)),
    ]);
  }

  // ---- the app-wide "+" (website floating dock) -----------------------------------------

  static int _dockHandled = 0;

  void _onDockOpen() {
    if (!mounted || FloatingDock.openLoggingLibrary.value <= _dockHandled) return;
    _dockHandled = FloatingDock.openLoggingLibrary.value;
    final state = account.view?.state ?? const {};
    final task = asMap(state['currentTask']);
    if (state['sessionActive'] != true || task == null) {
      showLogSheet(context, account); // no session: log any title (Batch Log)
      return;
    }
    if (_task == null) _openForm(task);
    _openLibrarySheet();
  }

  void _publishDockExtras(bool formOpen) {
    final want = formOpen && !_busy;
    if (want == FloatingDock.extras.value.isNotEmpty) return;
    FloatingDock.extras.value = want
        ? [DockAction('Save & get next task', 'Save this log and open the next task', Icons.task_alt_rounded, _quickSave)]
        : const [];
  }

  Future<void> _quickSave() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await Future<void>.delayed(Duration.zero);
    final view = account.view;
    final task = _task, draft = _logDraft;
    if (view == null || task == null || draft == null || !mounted) return;
    final problem = _editor(view)!.validate();
    if (problem != null) {
      setState(() => _error = problem);
      _snack(problem);
      return;
    }
    // Reuse the card's figure when it is for exactly this log.
    XpPreview? xp = _xp != null && !_xpBusy && _xpKey == _currentXpKey() ? _xp : null;
    if (xp == null) {
      setState(() => _busy = true);
      try {
        xp = await account.previewXp(task, draft);
      } catch (_) {
        xp = _xp;
      }
      if (!mounted) return;
      setState(() => _busy = false);
    }
    if (!mounted) return;
    final total = xp != null && xp.error == null && xp.eligible ? xp.total : null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Save & get next task?'),
        content: Text(total == null ? 'Save this log and get your next task.' : 'This log earns +${fmtNumber(total)} XP.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not yet')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok == true && mounted) await _submit();
  }

  /// Discord: while the form is open the title and progress come from the log
  /// draft (the entry edited last, the first, or all of them — Settings), so
  /// typing "13" shows 13 right away; "Up next" while a recommendation waits.
  void _reportPresence(AccountView view, Map<String, dynamic>? task, bool formOpen) {
    // 7.1.1: Consuming… reads the draft as it is on this page right now.
    final liveTask = _task, liveDraft = _logDraft;
    PresenceHub.instance.liveLog = formOpen && liveTask != null && liveDraft != null
        ? () => (state: view.state, task: liveTask, logDraft: liveDraft)
        : null;
    PresenceInfo? info;
    final t = formOpen ? _task : task;
    if (t != null && (formOpen || view.state['sessionActive'] == true)) {
      Map<String, dynamic>? itemOf(Object? id) =>
          jsStr(id).isEmpty ? null : view.library.where((x) => x.id == jsStr(id)).firstOrNull?.raw;
      final ed = formOpen ? _editor(view) : null;
      final entries = ed?.entries.where((e) => jsStr(e['title']).isNotEmpty || jsTruthy(e['libraryId'])).toList() ?? const [];
      Map<String, dynamic>? entry;
      if (entries.isNotEmpty) {
        final mode = DiscordPresence.instance.config.draftEntry;
        if (mode == 'first') {
          entry = entries.first;
        } else {
          entry = entries.last;
          var latest = -1.0;
          for (final e in entries) {
            final at = jsNum(e['v369UpdatedAt']);
            if (at > latest) {
              latest = at;
              entry = e;
            }
          }
          if (latest <= 0) entry = entries.last;
        }
      }
      final item = itemOf(entry?['libraryId'] ?? t['libraryId']);
      final cat = view.category(jsStr(item?['categoryId'] ?? entry?['categoryId'] ?? t['categoryId']));
      final data = item ?? <String, dynamic>{'title': entry?['title'] ?? t['title'], 'categoryId': cat.id};
      double? progress, before;
      String? season;
      if (ed != null && entry != null && item != null) {
        final d = draftProgress(ed, item, entry);
        progress = d.progress;
        before = d.before;
        season = d.season;
      }
      final others = entries.length > 1 ? entries.length - 1 : 0;
      final allMode = DiscordPresence.instance.config.draftEntry == 'all' && others > 0;
      info = titlePresence(
        formOpen ? 'logging' : 'upNext',
        allMode ? {...data, 'title': '${cleanTitle(data['title'])} + $others more'} : data,
        cat,
        progress: progress,
        before: before,
        season: season,
        more: others > 0 && !allMode ? '+$others more' : '',
        count: entries.length,
        action: formOpen ? 'Logging' : '',
      );
    }
    PresenceHub.instance.section(Section.log, info);
  }

  // ---- Quick entries -------------------------------------------------------------------

  Widget _quickEntry(AccountView view, LogDraftEditor ed, int index, Map<String, dynamic> e, int pos, int count) {
    final item = ed.item(e['libraryId']);
    final cat = item != null ? view.category(jsStr(item['categoryId'])) : view.category(jsStr(_task!['categoryId']));
    final qty = jsNum(e['qty']);
    final collapsed = _isCollapsed(e, 'v379QuickCollapsed');
    final progressMode = ed.mode == 'progress';
    // 8.0.1: the name the title-language settings choose (English, Romanised…).
    final title = view.shownName(cleanTitle(e['title']));
    final parts = <String>[
      cat.name,
      if (item != null) statusName(jsStr(item['status']).isEmpty ? 'planned' : jsStr(item['status'])),
      if (item != null) jsTruthy(item['total']) ? '${_num(item['progress'])}/${_num(item['total'])}' : 'Progress ${_num(item['progress'])}',
      if (item == null) 'New title',
      if (LogDraftEditor.seasonsOf(item).isNotEmpty) '${LogDraftEditor.seasonsOf(item).length} seasons',
      if (e['isRepeat'] == true) 'Rewatch / reread',
    ];
    final start = math.max(0.0, jsNum(e['v179StartProgress']));
    final total = item == null ? 0.0 : jsNum(item['total']).floorToDouble();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
      decoration: BoxDecoration(color: MF.raised, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _entryCover(view, item, e, cat, collapsed ? 30 : 44),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(
                collapsed ? '+${fmtNumber(qty)} ${_word(titleUnit(item, cat.raw), qty)}' : parts.join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: MF.textDim, fontSize: 12),
              ),
            ]),
          ),
          _collapseButton(collapsed, () => _toggleFlag(e, 'v379QuickCollapsed')),
          _entryMenu(view, index, pos, count, title),
        ]),
        if (!collapsed && item != null && ed.isPartsEntry(e)) ...[
          const SizedBox(height: 8),
          _partsControls(ed, index, e, item, cat),
        ] else if (!collapsed) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(
                child: progressMode
                    ? CommitField(
                        key: ValueKey('end-${entryKey(e)}'),
                        value: _plain(e['v179EndProgress']),
                        label: _progressLabel(item, cat),
                        min: start.floor(),
                        max: total > 0 ? math.max(start, total).floor() : _stepLimit,
                        helper: item == null ? null : 'Saved at ${_num(start)}${jsTruthy(item['total']) ? ' of ${_num(item['total'])}' : ''}',
                        onCommit: (t) => _edit((x) {
                          final v = double.tryParse(t.replaceAll(',', '.')) ?? 0;
                          if (item == null) {
                            x.setNewTitleEnd(index, v);
                          } else {
                            x.setEntryEnd(index, v);
                          }
                          return null;
                        }),
                      )
                    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        CommitField(
                          key: ValueKey('qty-${entryKey(e)}-${_plain(qty)}'),
                          value: _plain(qty),
                          label: 'Amount consumed',
                          decimal: false,
                          min: 0,
                          max: total > 0 ? math.max(0, total - start).floor() : _stepLimit,
                          onCommit: (t) => _edit((x) {
                            x.setEntryQty(index, double.tryParse(t.replaceAll(',', '.')) ?? 0);
                            return null;
                          }),
                        ),
                        AmountAdder(
                          sumKey: 'quick-${entryKey(e)}',
                          current: qty,
                          onTotal: (v) => _edit((x) {
                            x.setEntryQty(index, v);
                            return null;
                          }),
                        ),
                      ]),
              ),
              const SizedBox(width: 12),
              Text(
                '+${fmtNumber(qty)} ${_word(titleUnit(item, cat.raw), qty)}',
                style: TextStyle(fontWeight: FontWeight.w800, color: qty > 0 ? MF.accent : MF.textDim),
              ),
            ]),
          ),
          _beforeAfter(ed, e, item, cat),
        ],
      ]),
    );
  }

  String _progressLabel(Map<String, dynamic>? item, Category cat) => '${_cap(_word(titleUnit(item, cat.raw), 1))} reached';

  /// Website v577: a by-parts title's chips and one line per chosen part, with
  /// its own counter and bar ("Competitive · Match 41 → 44 (+3)").
  Widget _partsControls(LogDraftEditor ed, int index, Map<String, dynamic> e, Map<String, dynamic> item, Category cat,
      {bool adv = false}) {
    // Website v580: Advanced logging too — Progress Reached gives reached
    // boxes; Per Unit and Amount Consumed give amounts (backed by the units).
    final reached = (adv ? LogDraftEditor.method(e) == 'last' : ed.mode == 'progress') && e['isRepeat'] != true;
    final moves = adv ? ed.advParts(index) : cleanMoves(item, partMovesOf(e));
    final chosen = {for (final m in moves) m.id: m.qty};
    final parts = titleParts(item);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text('Parts', style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w800)),
          const Spacer(),
          Text('${parts.length} part${parts.length == 1 ? '' : 's'} · ${fmtNumber(chosen.values.fold(0.0, (a, b) => a + b))} in all',
              style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final p in parts)
            FilterChip(
              label: Text(partName(p)),
              selected: chosen.containsKey(jsStr(p['id'])),
              onSelected: (_) => _edit((x) {
                if (adv) return x.toggleAdvPart(index, jsStr(p['id']));
                if (chosen.length == 1 && chosen.containsKey(jsStr(p['id']))) return 'Keep at least one part, or remove the title.';
                x.togglePartAt(index, jsStr(p['id']));
                return null;
              }),
            ),
        ]),
        for (final p in parts)
          if (chosen.containsKey(jsStr(p['id'])))
            Builder(builder: (_) {
              final id = jsStr(p['id']);
              final q = chosen[id] ?? 0, from = jsNum(p['progress']), total = jsNum(p['total']);
              final to = total > 0 && from + q > total ? total : from + q;
              final unit = partUnit(p, item, cat.raw);
              return Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: MF.border)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Expanded(child: Text(partName(p), style: const TextStyle(fontWeight: FontWeight.w800))),
                    SizedBox(
                      width: 156,
                      child: CommitField(
                        key: ValueKey('part-${entryKey(e)}-$id-$reached-${_plain(reached ? to : q)}'),
                        value: _plain(reached ? to : q),
                        label: reached ? '${_cap(_word(unit, 1))} reached' : 'Amount',
                        decimal: false,
                        min: reached ? from.floor() : 0,
                        max: reached && total > 0 ? total.floor() : _stepLimit,
                        onCommit: (t) => _edit((x) {
                          final v = double.tryParse(t.replaceAll(',', '.')) ?? 0;
                          if (adv) return x.setAdvPart(index, id, v);
                          x.setPartAt(index, id, v);
                          return null;
                        }),
                      ),
                    ),
                  ]),
                  if (!reached)
                    Align(
                      alignment: Alignment.centerRight,
                      child: AmountAdder(
                        sumKey: 'part-${adv ? 'adv' : 'quick'}-${entryKey(e)}-$id',
                        current: q,
                        onTotal: (v) => _edit((x) {
                          if (adv) return x.setAdvPart(index, id, v);
                          x.setPartAt(index, id, v);
                          return null;
                        }),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    '${reached ? '${_cap(_word(unit, 1))} ${_num(from)} → ${_num(to)} ' : ''}(+${fmtNumber(q)} ${_word(unit, q)})'
                    '${total > 0 ? ' · ${_num(to)}/${_num(total)}${to >= total ? ' ✓' : ''}' : ''}'
                    ' · ${fmtMinutes(jsRound(q * partSeconds(p, item, cat.raw) / 60))}',
                    style: TextStyle(color: MF.textDim, fontSize: 12),
                  ),
                  if (total > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: LinearProgressIndicator(value: (to / total).clamp(0, 1).toDouble(), minHeight: 5),
                    ),
                ]),
              );
            }),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
              adv
                  ? '+${fmtNumber(movesQty(moves))} in all · ${fmtMinutes(partsMinutes(item, cat.raw, moves))}'
                  : '+${fmtNumber(jsNum(e['qty']))} in all · ${fmtMinutes(partsMinutes(item, cat.raw, moves))} · title ${_num(jsNum(e['v179StartProgress']))} → ${_num(jsNum(e['v179EndProgress']))}',
              style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w700)),
        ),
      ]),
    );
  }

  /// "Episode 12 → 15 / 28" for an entry: where the title stands before this
  /// log and where it will be after it (website v179 start / end progress,
  /// v369 projection for itemized logs), live as the draft changes.
  Widget _beforeAfter(LogDraftEditor ed, Map<String, dynamic> e, Map<String, dynamic>? item, Category cat) {
    if (item == null) return const SizedBox.shrink();
    final repeat = e['isRepeat'] == true;
    final start = e['v179StartProgress'];
    final before = repeat ? 0.0 : (start == null || (start is String && start.trim().isEmpty) ? LogDraftEditor.startProgress(item) : jsNum(start));
    final double after;
    if (ed.itemized) {
      after = ed.projectedProgress(item, e);
    } else if (ed.mode == 'progress' && e['v179EndProgress'] != null) {
      after = jsNum(e['v179EndProgress']);
    } else {
      after = before + jsNum(e['qty']);
    }
    final total = jsNum(item['total']);
    final season = jsStr(ed.selectedSeason(e, item)?['name']);
    final done = total > 0 && after >= total;
    final noun = _cap(_word(titleUnit(item, cat.raw), 1));
    final bar = repeat ? null : _seasonBar(ed, e, item, cat);
    // 12.0.0 (website v582): the same bar for the whole title — the only bar
    // for titles without seasons, an extra "Total" bar under the season's.
    final totalBar = repeat || total <= 0 || isByParts(item)
        ? null
        : _progressBar(bar != null || LogDraftEditor.seasonsOf(item).isNotEmpty ? 'Total · $noun' : noun, before, after, total);
    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 8),
      child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 4, children: [
        Icon(Icons.trending_flat_rounded, size: 16, color: MF.textDim),
        Text.rich(TextSpan(children: [
          if (season.isNotEmpty) TextSpan(text: '$season · ', style: TextStyle(color: MF.textDim)),
          TextSpan(text: '$noun ${_num(before)}', style: TextStyle(color: MF.textDim)),
          const TextSpan(text: '  →  '),
          TextSpan(text: done ? 'Completed' : _num(after), style: TextStyle(fontWeight: FontWeight.w900, color: done ? MF.good : MF.text)),
          if (total > 0 && !done) TextSpan(text: ' / ${_num(total)}', style: TextStyle(color: MF.textDim)),
        ]), style: const TextStyle(fontSize: 13)),
        if (repeat)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: MF.accentSoft, borderRadius: BorderRadius.circular(8)),
            child: Text('Starts at 0 (rewatch / reread)', style: TextStyle(fontSize: 11, color: MF.accent, fontWeight: FontWeight.w700)),
          ),
        if (bar != null) bar,
        if (totalBar != null) totalBar,
      ]),
    );
  }

  /// One progress bar: "Label 12 → 15 / 28 (+3)" over a bar.
  Widget _progressBar(String label, double from, double to, double total) {
    if (total > 0 && to > total) to = total;
    if (to < from) to = from;
    return SizedBox(
      width: double.infinity,
      child: Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: MF.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            '$label ${_num(from)} → ${_num(to)}${total > 0 ? ' / ${_num(total)}${to >= total ? ' ✓' : ''}' : ''} (+${_num(to - from)})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          if (total > 0)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Stack(children: [
                LinearProgressIndicator(value: (to / total).clamp(0, 1).toDouble(), minHeight: 4, color: MF.accent.withValues(alpha: .45)),
                LinearProgressIndicator(value: (from / total).clamp(0, 1).toDouble(), minHeight: 4, backgroundColor: Colors.transparent),
              ]),
            ),
        ]),
      ),
    );
  }

  /// Website v577: with a season selected, its own counter and bar
  /// ("Season 2 · Episode 3 → 5 / 12"), in Progress reached and Advanced.
  Widget? _seasonBar(LogDraftEditor ed, Map<String, dynamic> e, Map<String, dynamic> item, Category cat) {
    if (isByParts(item)) return null;
    final Map<String, dynamic>? season;
    double to;
    if (ed.itemized) {
      season = ed.selectedSeason(e, item);
      if (season == null) return null;
      to = LogDraftEditor.contiguousProgress(season['progress'], [...ed.knownUnits(item), ...ed.units(e)], jsStr(season['id']), season['total']);
    } else {
      if (e['v252UseSeasonView'] != true || e['v252SeasonEpisode'] == null) return null;
      season = LogDraftEditor.seasonsOf(item).where((s) => jsStr(s['id']) == jsStr(e['v252SeasonId'])).firstOrNull;
      if (season == null) return null;
      to = jsNum(e['v252SeasonEpisode']);
    }
    final from = jsNum(season['progress']), total = jsNum(season['total']);
    if (total > 0 && to > total) to = total;
    if (to < from) to = from;
    return SizedBox(
      width: double.infinity,
      child: Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: MF.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            '${jsStr(season['name']).isEmpty ? 'Season' : jsStr(season['name'])} · ${_cap(_word(titleUnit(item, cat.raw), 1))} ${_num(from)} → ${_num(to)}'
            '${total > 0 ? ' / ${_num(total)}${to >= total ? ' ✓' : ''}' : ''} (+${_num(to - from)})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          if (total > 0)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: LinearProgressIndicator(value: (to / total).clamp(0, 1).toDouble(), minHeight: 4),
            ),
        ]),
      ),
    );
  }

  // ---- Advanced entries ------------------------------------------------------------------

  static const _shownUnits = 40;

  Widget _unitEntry(AccountView view, LogDraftEditor ed, int index, Map<String, dynamic> e, int pos, int count) {
    final item = ed.item(e['libraryId']);
    final cat = view.category(jsStr(item?['categoryId'] ?? _task!['categoryId']));
    final units = ed.units(e);
    final method = LogDraftEditor.method(e);
    final seasons = LogDraftEditor.seasonsOf(item);
    final selected = item == null ? null : ed.selectedSeason(e, item);
    final noun = _cap(_word(titleUnit(item, cat.raw), 1));
    final collapsed = _isCollapsed(e, 'v369Collapsed');
    final showAll = e['v369ShowAll'] == true;
    // 8.0.1: the name the title-language settings choose (English, Romanised…).
    final title = view.shownName(cleanTitle(e['title']));
    final first = showAll || units.length <= _shownUnits ? 0 : units.length - _shownUnits;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 10, 4, 12),
      decoration: BoxDecoration(color: MF.raised, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _entryCover(view, item, e, cat, collapsed ? 30 : 44),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(
                '${units.length} ${_word(titleUnit(item, cat.raw), units.length)} · ${_hms(ed.runtimeSeconds(e))}'
                '${item != null ? ' · saved ${_num(item['progress'])}${jsTruthy(item['total']) ? '/${_num(item['total'])}' : ''}' : ''}'
                '${e['isRepeat'] == true ? ' · rewatch' : ''}',
                style: TextStyle(color: MF.textDim, fontSize: 12),
              ),
            ]),
          ),
          _collapseButton(collapsed, () => _toggleFlag(e, 'v369Collapsed')),
          _entryMenu(view, index, pos, count, title),
        ]),
        if (!collapsed) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Wrap(spacing: 6, children: [
                  for (final m in const [('unit', 'Per Unit'), ('last', 'Progress Reached'), ('amount', 'Amount Consumed')])
                    ChoiceChip(
                      label: Text(m.$2),
                      selected: method == m.$1,
                      onSelected: (_) => _edit((x) {
                        x.setMethod(index, m.$1);
                        return null;
                      }),
                    ),
                ]),
              ),
              _beforeAfter(ed, e, item, cat),
              if (item != null && isByParts(item)) ...[
                const SizedBox(height: 8),
                _partsControls(ed, index, e, item, cat, adv: true),
              ] else if (seasons.isNotEmpty) ...[
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  key: ValueKey('season-${entryKey(e)}-${jsStr(selected?['id'])}'),
                  initialValue: jsStr(selected?['id']).isEmpty ? null : jsStr(selected?['id']),
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Season'),
                  items: [
                    for (final s in seasons)
                      DropdownMenuItem(
                        value: jsStr(s['id']),
                        child: Text('${jsStr(s['name'])} · ${_num(s['progress'])}${s['total'] != null ? '/${_num(s['total'])}' : ''}',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => _edit((x) {
                    if (v != null) x.selectSeason(index, v);
                    return null;
                  }),
                ),
              ],
              const SizedBox(height: 8),
              if (method == 'unit') ...[
                if (first > 0)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(children: [
                      Expanded(
                        child: Text('Showing the last $_shownUnits of ${units.length}',
                            style: TextStyle(color: MF.textDim, fontSize: 12)),
                      ),
                      TextButton(onPressed: () => _toggleFlag(e, 'v369ShowAll'), child: const Text('Show all')),
                    ]),
                  ),
                for (var p = first; p < units.length; p++) _unitRow(ed, index, p, units[p], noun),
                if (showAll && units.length > _shownUnits)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(onPressed: () => _toggleFlag(e, 'v369ShowAll'), child: Text('Show the last $_shownUnits')),
                  ),
                if (item != null && !isByParts(item)) _addUnitRow(ed, index, e, item, selected, cat, noun),
              ] else
                _bulkPanel(ed, index, e, item, selected, cat, method),
            ]),
          ),
        ],
      ]),
    );
  }

  /// The website's "Log another episode" row: type (or step) the number, then
  /// log exactly that number. "Log rewatch / reread" logs a number behind your
  /// saved progress as a rewatch.
  Widget _addUnitRow(LogDraftEditor ed, int index, Map<String, dynamic> e, Map<String, dynamic> item,
      Map<String, dynamic>? season, Category cat, String noun) {
    final next = ed.nextShown(e, item);
    final limit = jsNum(season != null ? season['total'] : null).floor();
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Log another ${_word(titleUnit(item, cat.raw), 1)}', style: const TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        CommitField(
          key: ValueKey('next-${entryKey(e)}-${jsStr(season?['id'])}'),
          value: '$next',
          label: '$noun number',
          decimal: false,
          min: 1,
          max: limit > 0 ? limit : _stepLimit,
          onCommit: (t) => _edit((x) {
            x.setNext(index, int.tryParse(t.trim()) ?? 1);
            return null;
          }),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          FilledButton.icon(
            onPressed: () {
              FocusScope.of(context).unfocus(); // apply a number still being typed first
              _edit((x) => x.addUnit(index));
            },
            icon: const Icon(Icons.add_rounded),
            label: Text('Log $noun'),
          ),
          OutlinedButton.icon(
            onPressed: () {
              FocusScope.of(context).unfocus();
              _edit((x) => x.addUnit(index, forceRepeat: true));
            },
            icon: const Icon(Icons.replay_rounded),
            label: const Text('Log rewatch / reread'),
          ),
        ]),
      ]),
    );
  }

  /// The website's per-unit "Episode #" box.
  Future<void> _editUnitNumber(int index, int pos, String noun, int current) async {
    final c = TextEditingController(text: '$current');
    final n = await showDialog<int>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('$noun number'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: '$noun #'),
          onSubmitted: (t) => Navigator.pop(d, int.tryParse(t)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, int.tryParse(c.text)), child: const Text('Save')),
        ],
      ),
    );
    c.dispose();
    if (n == null || n == current || !mounted) return;
    _edit((x) => x.editUnit(index, pos, 'number', n));
  }

  Widget _unitRow(LogDraftEditor ed, int index, int pos, Map<String, dynamic> u, String noun) {
    final seconds = LogDraftEditor.unitSeconds(u);
    final season = jsTruthy(u['seasonName']) ? '${jsStr(u['seasonName'])} · ' : '';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$season$noun ${_num(u['number'])}${u['isRepeat'] == true ? ' · rewatch' : ''}',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            Wrap(spacing: 4, children: [
              ActionChip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.tag_rounded, size: 16),
                tooltip: 'Change the $noun number',
                label: Text('$noun # ${_num(u['number'])}'),
                onPressed: () => _editUnitNumber(index, pos, noun, jsNum(u['number']).floor()),
              ),
              ActionChip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.timer_outlined, size: 16),
                label: Text(_hms(seconds)),
                onPressed: () => _editDuration(index, pos, seconds),
              ),
              ActionChip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.schedule_rounded, size: 16),
                label: Text(_when(jsNum(u['loggedAt']))),
                onPressed: () => _editTime(index, pos, jsNum(u['loggedAt']).toInt()),
              ),
            ]),
          ]),
        ),
        IconButton(
          tooltip: u['isRepeat'] == true ? 'Mark as first watch' : 'Mark as rewatch',
          icon: Icon(Icons.replay_rounded, color: u['isRepeat'] == true ? MF.accent : MF.textDim),
          onPressed: () => _edit((x) => x.toggleUnitRepeat(index, pos)),
        ),
        IconButton(
          tooltip: 'Remove',
          icon: const Icon(Icons.close_rounded),
          onPressed: () => _edit((x) {
            x.removeUnit(index, pos);
            return null;
          }),
        ),
      ]),
    );
  }

  Future<int?> _askDuration(String title, num seconds) {
    final s = seconds.round();
    final h = TextEditingController(text: '${s ~/ 3600}');
    final m = TextEditingController(text: '${s % 3600 ~/ 60}');
    final sec = TextEditingController(text: '${s % 60}');
    InputDecoration d(String l) => InputDecoration(labelText: l);
    final f = [FilteringTextInputFormatter.digitsOnly];
    return showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Row(children: [
          Expanded(child: TextField(controller: h, keyboardType: TextInputType.number, inputFormatters: f, decoration: d('Hours'))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: m, keyboardType: TextInputType.number, inputFormatters: f, decoration: d('Minutes'))),
          const SizedBox(width: 8),
          Expanded(child: TextField(controller: sec, keyboardType: TextInputType.number, inputFormatters: f, decoration: d('Seconds'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final hh = int.tryParse(h.text) ?? 0, mm = (int.tryParse(m.text) ?? 0).clamp(0, 59), ss = (int.tryParse(sec.text) ?? 0).clamp(0, 59);
              Navigator.pop(c, hh * 3600 + mm * 60 + ss);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _editDuration(int index, int pos, num seconds) async {
    final total = await _askDuration('Runtime', seconds);
    if (total == null || !mounted) return;
    _edit((x) {
      // Same as typing h, m and s into the website's three duration boxes.
      x.editUnit(index, pos, 'duration-0', total ~/ 3600);
      x.editUnit(index, pos, 'duration-1', total % 3600 ~/ 60);
      return x.editUnit(index, pos, 'duration-2', total % 60);
    });
  }

  Future<int?> _askWhen(int initialMs) async {
    final initial = DateTime.fromMillisecondsSinceEpoch(initialMs);
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(2000),
      lastDate: now,
    );
    if (day == null || !mounted) return null;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial));
    if (time == null) return null;
    return DateTime(day.year, day.month, day.day, time.hour, time.minute).millisecondsSinceEpoch;
  }

  Future<void> _editTime(int index, int pos, int current) async {
    final when = await _askWhen(current);
    if (when == null || !mounted) return;
    _edit((x) => x.editUnit(index, pos, 'time', when));
  }

  Widget _bulkPanel(LogDraftEditor ed, int index, Map<String, dynamic> e, Map<String, dynamic>? item,
      Map<String, dynamic>? season, Category cat, String method) {
    if (item == null) return const SizedBox.shrink();
    final rel = ed.relevant(e, item);
    final base = LogDraftEditor.bulkBase(e, item, season);
    final highest = rel.units.isEmpty ? base : rel.units.map((u) => jsNum(u['number']).toInt()).reduce((a, b) => a > b ? a : b);
    final value = method == 'last' ? highest : rel.units.length;
    final label = method == 'last' ? '${_cap(_word(titleUnit(item, cat.raw), 1))} reached' : 'Amount consumed';
    // `mf504AdvancedBounds`.
    final limit = jsNum(season != null ? season['total'] : item['total']).floor();
    final countMax = math.min(2000, limit > 0 ? math.max(0, limit - base) : 2000);
    final stamp = ed.bulkStamp(e, method);
    final manual = e['v394RuntimeManual'] == true;
    final parts = isByParts(item);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!parts) CommitField(
        key: ValueKey('bulk-${entryKey(e)}-$method-${jsStr(season?['id'])}-$value'),
        value: '$value',
        label: label,
        decimal: false,
        min: method == 'last' ? base : 0,
        max: method == 'last' ? base + countMax : countMax,
        helper: 'Saved progress: $base · draft: ${rel.units.length} ${_word(titleUnit(item, cat.raw), rel.units.length)}',
        onCommit: (t) => _setQuantity(index, t),
      ),
      if (!parts && method == 'amount')
        AmountAdder(
          sumKey: 'adv-${entryKey(e)}-${jsStr(season?['id'])}',
          current: value.toDouble(),
          onTotal: (v) => _setQuantity(index, fmtN(v)),
        ),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: ActionChip(
          avatar: const Icon(Icons.schedule_rounded, size: 16),
          label: Text('Consumed at ${_when(stamp)}'),
          onPressed: () async {
            final when = await _askWhen(stamp);
            if (when != null && mounted) _edit((x) => x.setWhen(index, when));
          },
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Customize total runtime'),
            Text(manual ? _hms(ed.runtimeSeconds(e)) : 'Automatic: ${_hms(ed.runtimeSeconds(e))}',
                style: TextStyle(color: MF.textDim, fontSize: 12)),
          ]),
        ),
        Switch(value: manual, onChanged: (v) => _edit((x) => x.toggleRuntime(index, v))),
      ]),
      if (manual)
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.timer_outlined),
            label: const Text('Set total runtime'),
            onPressed: () async {
              final total = await _askDuration('Total runtime', ed.runtimeSeconds(e));
              if (total != null && mounted) {
                _edit((x) {
                  x.setRuntime(index, total);
                  return null;
                });
              }
            },
          ),
        ),
      if (manual)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: RuntimeToolButtons(
            state: () => account.view?.state,
            onSeconds: (secs) => _edit((x) {
              x.setRuntime(index, secs);
              return null;
            }),
          ),
        ),
    ]);
  }

  Future<void> _setQuantity(int index, String text) async {
    final view = account.view;
    final ed = view == null ? null : _editor(view);
    if (ed == null) return;
    final n = int.tryParse(text.trim());
    if (n == null || n < 0) {
      _snack('Enter a valid whole unit number.');
      setState(() {});
      return;
    }
    if (ed.quantityReplacesDetail(index)) {
      var ok = false;
      await _confirm(
        'Replace detailed entries?',
        'Changing this number replaces the detailed unit entries (numbers, times, runtimes or rewatch flags) for this season. '
            'Only the unsaved draft changes.',
        'Replace',
        () => ok = true,
      );
      if (!ok || !mounted) {
        if (mounted) setState(() {});
        return;
      }
    }
    _edit((x) => x.setQuantity(index, n));
  }
}

/// A number field that applies its value when you leave it or press enter
/// (the website's `onchange`), not on every keystroke.
class CommitField extends StatefulWidget {
  const CommitField({
    super.key,
    required this.value,
    required this.onCommit,
    this.label,
    this.helper,
    this.decimal = true,
    this.min,
    this.max,
  });

  final String value;
  final ValueChanged<String> onCommit;
  final String? label;
  final String? helper;
  final bool decimal;

  /// With both set, − and + buttons step the whole number by one within
  /// [min]–[max] (the website's v504 quantity steppers). Typing still works.
  final int? min, max;

  @override
  State<CommitField> createState() => _CommitFieldState();
}

class _CommitFieldState extends State<CommitField> {
  late final TextEditingController _c = TextEditingController(text: widget.value);
  final FocusNode _focus = FocusNode();
  String? _sent; // the last value handed to onCommit (blur and enter both fire)

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(CommitField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _sent = null;
    if (!_focus.hasFocus && _c.text != widget.value) {
      _c.text = widget.value;
      _sent = null;
    }
  }

  void _commit() {
    final t = _c.text.trim();
    if (t == widget.value || t == _sent) return;
    _sent = t;
    widget.onCommit(t);
  }

  @override
  void dispose() {
    _focus.dispose();
    _c.dispose();
    super.dispose();
  }

  int? get _current {
    final n = num.tryParse(_c.text.trim().replaceAll(',', '.')) ?? num.tryParse(widget.value.replaceAll(',', '.'));
    return n?.floor();
  }

  void _step(int delta) {
    final lo = widget.min!, hi = widget.max!;
    final current = _current;
    if (current == null) return;
    final next = (current + delta).clamp(lo, hi < lo ? lo : hi);
    if (next == current) return;
    _c.text = '$next';
    _sent = '$next';
    widget.onCommit('$next');
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: _c,
      focusNode: _focus,
      keyboardType: TextInputType.numberWithOptions(decimal: widget.decimal),
      inputFormatters: [FilteringTextInputFormatter.allow(widget.decimal ? RegExp(r'[0-9.,]') : RegExp(r'[0-9]'))],
      decoration: InputDecoration(labelText: widget.label, helperText: widget.helper, isDense: true),
      onChanged: widget.min == null ? null : (_) => setState(() {}), // keep − / + enabled correctly
      onSubmitted: (_) => _commit(),
      onTapOutside: (_) => _focus.unfocus(),
    );
    final lo = widget.min, hi = widget.max;
    if (lo == null || hi == null) return field;
    final current = _current;
    final what = (widget.label ?? 'value').toLowerCase();
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      IconButton.outlined(
        tooltip: 'Decrease $what',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.remove_rounded),
        onPressed: current == null || current <= lo ? null : () => _step(-1),
      ),
      const SizedBox(width: 6),
      Expanded(child: field),
      const SizedBox(width: 6),
      IconButton.outlined(
        tooltip: 'Increase $what',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.add_rounded),
        onPressed: current == null || current >= hi ? null : () => _step(1),
      ),
    ]);
  }
}
