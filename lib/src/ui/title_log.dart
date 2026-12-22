// 12.0.0 (website v582): log from the title's page — Quick (an amount, in a
// season or a part) or Advanced (progress reached, minutes, date, note), then
// "Log now" or "Add to Logging".

import 'package:flutter/material.dart';

import '../data/account_controller.dart';
import '../logic/log_draft.dart';
import '../logic/log_engine.dart';
import '../logic/title_log.dart';
import '../logic/title_parts.dart';
import '../logic/title_units.dart';
import '../state/models.dart';
import '../util/js.dart';
import 'amount_adder.dart';
import 'log_sheet.dart' show showLogSheet;
import 'theme.dart';
import 'widgets.dart';

class TitleLogCard extends StatefulWidget {
  const TitleLogCard({super.key, required this.account, required this.title, required this.category});
  final AccountController account;
  final LibraryTitle title;
  final Category category;

  @override
  State<TitleLogCard> createState() => _TitleLogCardState();
}

class _TitleLogCardState extends State<TitleLogCard> {
  bool _advanced = false;
  bool _reachedMode = false;
  double _amount = 1;
  String? _seasonId;
  String? _partId;
  final _reached = TextEditingController();
  final _amountCtl = TextEditingController(text: '1');
  final _minutes = TextEditingController();
  final _note = TextEditingController();
  DateTime? _date;
  bool _busy = false;
  String? _error;

  Map<String, dynamic> get _raw => widget.title.raw;

  @override
  void initState() {
    super.initState();
    _seasonId = isByParts(_raw) ? null : jsStr(currentSeason(_raw)?['id']).isEmpty ? null : jsStr(currentSeason(_raw)?['id']);
    _partId = jsStr(defaultPart(_raw)?['id']).isEmpty ? null : jsStr(defaultPart(_raw)?['id']);
  }

  /// Sets the amount from − / + / quick add and shows it in the box.
  void _setAmount(double v) => setState(() {
        _amount = v;
        _amountCtl.text = fmtNumber(v);
      });

  @override
  void dispose() {
    _amountCtl.dispose();
    _reached.dispose();
    _minutes.dispose();
    _note.dispose();
    super.dispose();
  }

  TitleLogChoice get _choice => TitleLogChoice(
        amount: _amount,
        seasonId: _seasonId,
        partId: _partId,
        reached: _advanced && _reachedMode && !isByParts(_raw) ? double.tryParse(_reached.text.trim().replaceAll(',', '.')) : null,
        minutes: _advanced ? double.tryParse(_minutes.text.trim().replaceAll(',', '.')) : null,
      );

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _logNow() async {
    final entry = titleLogEntry(_raw, _choice);
    final p = previewEntry(widget.title, widget.category, entry);
    if (!(p.qty > 0)) {
      setState(() => _error = _reachedMode && _advanced ? 'Enter a number higher than ${fmtNumber(p.start)}.' : 'Enter an amount above 0.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final out = await widget.account.log([entry], note: _advanced ? _note.text : '', date: _advanced && _date != null ? isoDay(_date!) : null);
      if (!mounted) return;
      _snack('Logged ${fmtNumber(p.qty)} ${unitLabel(titleUnit(_raw, widget.category.raw), p.qty)} of ${widget.title.title}'
          ' · +${fmtNumber(out.xp)} XP${out.completed.isNotEmpty ? ' · Completed!' : ''}');
      setState(() {
        _amount = 1;
        _amountCtl.text = '1';
        _reached.clear();
        _minutes.clear();
        _note.clear();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addToLogging() async {
    final view = widget.account.view;
    if (view == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final choice = _choice;
    final form = addToLoggingForm(view.state, _raw, choice, now);
    if (form is String) {
      _snack(form);
      return;
    }
    if (form is Map<String, dynamic>) {
      await widget.account.saveDraft(form);
      if (mounted) _snack('Added to Logging');
      return;
    }
    final entry = titleLogEntry(_raw, choice);
    final p = previewEntry(widget.title, widget.category, entry);
    if (!(p.qty > 0)) {
      setState(() => _error = 'Enter an amount above 0.');
      return;
    }
    await widget.account.saveBatchDraft(addToBatchDraft(widget.account.batchDraft, widget.title, widget.category, entry, now));
    if (mounted) _snack('Added to Log any title — open it from the + button to save');
  }

  Widget _bar(String label, double from, double to, double total) {
    if (total > 0 && to > total) to = total;
    if (to < from) to = from;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: MF.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('$label ${fmtNumber(from)} → ${fmtNumber(to)}${total > 0 ? ' / ${fmtNumber(total)}${to >= total ? ' ✓' : ''}' : ''} (+${fmtNumber(to - from)})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        if (total > 0)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Stack(children: [
              LinearProgressIndicator(value: (to / total).clamp(0, 1).toDouble(), minHeight: 4, color: MF.accent.withValues(alpha: .45)),
              LinearProgressIndicator(value: (from / total).clamp(0, 1).toDouble(), minHeight: 4, backgroundColor: Colors.transparent),
            ]),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final raw = _raw, cat = widget.category;
    final parts = titleParts(raw);
    final seasons = isByParts(raw) ? const <Map<String, dynamic>>[] : LogDraftEditor.seasonsOf(raw);
    final repeat = widget.title.isCompleted;
    final part = parts.where((x) => jsStr(x['id']) == _partId).firstOrNull;
    final unit = part != null ? partUnit(part, raw, cat.raw) : titleUnit(raw, cat.raw);
    final noun = unitLabel(unit, 1);
    final cap = noun.isEmpty ? noun : '${noun[0].toUpperCase()}${noun.substring(1)}';
    final entry = titleLogEntry(raw, _choice);
    final p = previewEntry(widget.title, cat, entry);
    final season = seasons.where((s) => jsStr(s['id']) == _seasonId).firstOrNull;
    final total = jsNum(raw['total']);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(color: MF.raised, borderRadius: BorderRadius.circular(16), border: Border.all(color: MF.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(repeat ? 'Log a rewatch / reread' : 'Log', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: false, label: Text('Quick')), ButtonSegment(value: true, label: Text('Advanced'))],
            selected: {_advanced},
            onSelectionChanged: (v) => setState(() => _advanced = v.first),
          ),
        ]),
        const SizedBox(height: 10),
        if (parts.isNotEmpty)
          DropdownButtonFormField<String>(
            key: ValueKey('part$_partId'),
            initialValue: part == null ? null : _partId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Part'),
            items: [for (final x in parts) DropdownMenuItem(value: jsStr(x['id']), child: Text(partName(x), overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() => _partId = v),
          ),
        if (seasons.isNotEmpty && !repeat && !(_advanced && _reachedMode))
          DropdownButtonFormField<String>(
            key: ValueKey('season$_seasonId'),
            initialValue: season == null ? null : _seasonId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Season'),
            items: [
              for (final s in seasons)
                DropdownMenuItem(
                  value: jsStr(s['id']),
                  child: Text('${jsStr(s['name']).isEmpty ? 'Season' : jsStr(s['name'])} · ${fmtNumber(jsNum(s['progress']))}'
                      '${jsNum(s['total']) > 0 ? '/${fmtNumber(jsNum(s['total']))}' : ''}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => _seasonId = v),
          ),
        if (_advanced && !isByParts(raw))
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _reachedMode,
            onChanged: (v) => setState(() => _reachedMode = v),
            title: Text(_reachedMode ? '$cap reached' : 'Amount'),
            subtitle: Text(_reachedMode ? 'Type where you are now' : 'How much you consumed'),
          ),
        if (_advanced && _reachedMode && !isByParts(raw))
          TextField(
            controller: _reached,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: '$cap reached (now ${fmtNumber(p.start)})'),
            onChanged: (_) => setState(() {}),
          )
        else
          _AmountStepper(
            amount: _amount,
            unit: unitLabel(unit, _amount),
            controller: _amountCtl,
            onChanged: (v) => setState(() => _amount = v),
            onStep: (d) => _setAmount(_amount + d < 0 ? 0 : _amount + d),
          ),
        if (!(_advanced && _reachedMode && !isByParts(raw)))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              Text('Quick add', style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(width: 10),
              Flexible(
                child: AmountAdder(sumKey: 'title-log-${widget.title.id}', current: _amount, onTotal: (v) => _setAmount(v < 0 ? 0 : v)),
              ),
            ]),
          ),
        if (!repeat && part == null && season != null && entry.reached != null)
          _bar(jsStr(season['name']).isEmpty ? 'Season' : jsStr(season['name']), jsNum(season['progress']),
              jsNum(season['progress']) + (entry.reached! - p.start).clamp(0, double.infinity), jsNum(season['total'])),
        if (!repeat && part != null)
          _bar(partName(part), jsNum(part['progress']), jsNum(part['progress']) + _amount, jsNum(part['total'])),
        if (!repeat && !isByParts(raw) && total > 0) _bar(seasons.isNotEmpty ? 'Total · $cap' : cap, p.start, p.end, total),
        if (_advanced) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _minutes,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Minutes (auto: ${fmtMinutes(p.minutes)})'),
            onChanged: (_) => setState(() {}),
          ),
          TextField(controller: _note, decoration: const InputDecoration(labelText: 'Note')),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.event_rounded),
              label: Text(_date == null ? 'Today' : isoDay(_date!)),
              onPressed: () async {
                final d = await showDatePicker(context: context, firstDate: DateTime(2000), lastDate: DateTime.now(), initialDate: _date ?? DateTime.now());
                if (d != null) setState(() => _date = d);
              },
            ),
          ),
        ],
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('${fmtMinutes(p.minutes)} · +${fmtNumber(p.qty)} ${unitLabel(titleUnit(raw, cat.raw), p.qty)}',
              style: TextStyle(color: MF.textDim, fontSize: 12)),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: const TextStyle(color: MF.bad))),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text('Full log form'),
            onPressed: () {
              final navigator = Navigator.of(context);
              navigator.pop();
              showLogSheet(navigator.context, widget.account, libraryId: widget.title.id);
            },
          ),
        ),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _addToLogging,
              icon: const Icon(Icons.playlist_add_rounded),
              label: const Text('Add to Logging'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.icon(
              onPressed: _busy ? null : _logNow,
              icon: const Icon(Icons.check_rounded),
              label: const Text('Log now', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
        ]),
      ]),
    );
  }
}


/// 12.2.0: the amount on a title's page — − and + on the sides and the number
/// in the middle (type any amount; long numbers shrink to fit) with the unit
/// under it, whatever the unit's name.
class _AmountStepper extends StatelessWidget {
  const _AmountStepper({required this.amount, required this.unit, required this.controller, required this.onChanged, required this.onStep});
  final double amount;
  final String unit;
  final TextEditingController controller;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onStep;

  @override
  Widget build(BuildContext context) {
    final digits = controller.text.length;
    final size = digits <= 4 ? 28.0 : digits <= 6 ? 24.0 : digits <= 9 ? 19.0 : 16.0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(color: MF.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: MF.border)),
      child: Row(children: [
        IconButton.filledTonal(
          tooltip: 'Less',
          onPressed: amount > 0 ? () => onStep(-1) : null,
          icon: const Icon(Icons.remove_rounded),
        ),
        Expanded(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: controller,
              textAlign: TextAlign.center,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              maxLength: 12,
              style: TextStyle(fontSize: size, fontWeight: FontWeight.w900, height: 1.1, fontFeatures: const [FontFeature.tabularFigures()]),
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                counterText: '',
                contentPadding: EdgeInsets.zero,
              ),
              onChanged: (t) {
                final v = double.tryParse(t.trim().replaceAll(',', '.'));
                onChanged(v == null || v < 0 ? 0 : v);
              },
            ),
            Text(unit, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: MF.textDim, fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
        IconButton.filledTonal(tooltip: 'More', onPressed: () => onStep(1), icon: const Icon(Icons.add_rounded)),
      ]),
    );
  }
}
