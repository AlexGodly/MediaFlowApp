// Website v582 (`438-v582-systems.js` panel): MediaFlow system and categories
// that count as one. Saved to the account settings, shared with the website.

import 'package:flutter/material.dart';

import '../data/account_controller.dart';
import '../logic/recommend.dart';
import '../state/models.dart';
import '../util/js.dart';
import 'theme.dart';

class SystemsEditor extends StatefulWidget {
  const SystemsEditor({super.key, required this.account, required this.view});
  final AccountController account;
  final AccountView view;

  @override
  State<SystemsEditor> createState() => _SystemsEditorState();
}

class _SystemsEditorState extends State<SystemsEditor> {
  final _name = TextEditingController();
  final _picked = <String>{};
  double? _blend;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _settings => asMap(widget.view.state['settings']) ?? const {};
  Recommender get _r => Recommender(widget.view.state, now: DateTime.now().millisecondsSinceEpoch);

  Future<void> _set(String key, Object? value) => widget.account.setSetting([key], value, xp: false);

  List<Map<String, dynamic>> get _saved =>
      [for (final g in asList(_settings['mf582CategoryGroups'])) if (asMap(g) != null) asMap(g)!];

  Future<void> _addGroup() async {
    final taken = {for (final g in _r.mf582Groups) ...g.categoryIds};
    final ids = [for (final c in widget.view.categories) if (_picked.contains(c.id) && !taken.contains(c.id)) c.id];
    if (ids.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pick at least two categories')));
      return;
    }
    final byId = {for (final c in widget.view.categories) c.id: c.name};
    var name = _name.text.trim();
    if (name.isEmpty) name = ids.map((id) => byId[id] ?? '').where((n) => n.isNotEmpty).join(' + ');
    if (name.length > 80) name = name.substring(0, 80);
    final now = DateTime.now().millisecondsSinceEpoch;
    await _set('mf582CategoryGroups', [
      ..._saved,
      {'id': 'mf582g_${mediaFlowUid(now)}', 'name': name, 'categoryIds': ids, 'createdAt': now},
    ]);
    if (!mounted) return;
    setState(() {
      _picked.clear();
      _name.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('These categories now count as one')));
  }

  Widget _number(String label, int value, int min, int max, String key) => TextFormField(
        key: ValueKey('$key$value'),
        initialValue: '$value',
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: label),
        onFieldSubmitted: (v) {
          final n = int.tryParse(v.trim());
          if (n != null) _set(key, n.clamp(min, max));
        },
      );

  bool _pickOpen = false;

  Widget _since(BuildContext context, Recommender r) {
    final group = r.mf587Group;
    final date = r.mf587Since(group);
    Future<void> pick() async {
      final now = DateTime.now();
      final first = date.isEmpty ? now.subtract(const Duration(days: 30)) : DateTime.fromMillisecondsSinceEpoch(Mf582Systems.mf587DateMs(date));
      final d = await showDatePicker(context: context, firstDate: DateTime(2000), lastDate: now, initialDate: first);
      if (d == null) return;
      final map = Map<String, dynamic>.of(asMap(_settings['mf587Since']) ?? const {});
      map[group] = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      await _set('mf587Since', map);
      if (mounted) setState(() => _pickOpen = false);
    }

    Future<void> clear() async {
      final map = Map<String, dynamic>.of(asMap(_settings['mf587Since']) ?? const {})..remove(group);
      await _set('mf587Since', map);
      if (mounted) setState(() => _pickOpen = false);
    }

    final balanced = group == 'balanced';
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (!balanced)
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [ButtonSegment(value: false, label: Text('All time')), ButtonSegment(value: true, label: Text('From a date'))],
            selected: {date.isNotEmpty || _pickOpen},
            onSelectionChanged: (v) => v.first ? (date.isEmpty ? pick() : null) : clear(),
          ),
        if (balanced || date.isNotEmpty)
          OutlinedButton.icon(
            icon: const Icon(Icons.event_rounded, size: 18),
            label: Text(date.isEmpty ? 'Pick a start date' : 'From ${Mf582Systems.mf587DateLabel(date)}'),
            onPressed: pick,
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final sys = r.mf582System;
    final names = {for (final c in widget.view.categories) c.id: c.name};
    final taken = {for (final g in r.mf582Groups) ...g.categoryIds};
    final dim = TextStyle(color: MF.textDim, fontSize: 12);
    final window = _settings['mf582BalanceWindow'] == null ? '30' : jsStr(_settings['mf582BalanceWindow']);
    final standings = sys == 'catchup' ? r.mf582Standings() : const <({String name, double minutes})>[];
    final lead = standings.isEmpty || standings.first.minutes <= 0 ? 1.0 : standings.first.minutes;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DropdownButtonFormField<String>(
        key: ValueKey(sys),
        initialValue: sys,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'MediaFlow system'),
        items: [for (final s in mf582Systems) DropdownMenuItem(value: s, child: Text(mf582SystemNames[s]!, overflow: TextOverflow.ellipsis))],
        onChanged: (v) {
          if (v != null) _set('mf582System', v);
        },
      ),
      Padding(padding: const EdgeInsets.only(top: 6, bottom: 8), child: Text(mf582SystemHelp[sys]!, style: dim)),
      if (sys == 'linkedC') ...[
        Text('Blend: ${(_blend ?? r.mf582Blend.toDouble()).round()}% balanced', style: const TextStyle(fontWeight: FontWeight.w700)),
        Slider(
          value: _blend ?? r.mf582Blend.toDouble(),
          min: 0,
          max: 100,
          divisions: 20,
          label: '${(_blend ?? r.mf582Blend.toDouble()).round()}%',
          onChanged: (v) => setState(() => _blend = v),
          onChangeEnd: (v) async {
            await _set('mf582Blend', v.round());
            if (mounted) setState(() => _blend = null);
          },
        ),
        Text('0% = current MediaFlow, 100% = strictly balanced.', style: dim),
      ],
      if (sys == 'catchup') ...[
        Row(children: [
          Expanded(child: _number('Longest session (min)', r.mf582CatchupMax, 15, 600, 'mf582CatchupMaxMinutes')),
          const SizedBox(width: 12),
          Expanded(child: _number('When even (min)', r.mf582GoalMinutes, 5, 600, 'mf582BalancedMinutes')),
        ]),
        const SizedBox(height: 10),
        for (final s in standings)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              SizedBox(width: 96, child: Text(s.name, overflow: TextOverflow.ellipsis)),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(value: (s.minutes / lead).clamp(0.0, 1.0), minHeight: 8),
                ),
              ),
              const SizedBox(width: 8),
              Text(s.minutes < lead ? '${mf582Hours(s.minutes)} · ${mf582Hours(lead - s.minutes)} to go' : mf582Hours(s.minutes),
                  style: dim),
            ]),
          ),
      ],
      if (sys != 'current' && sys != 'catchup')
        Row(children: [
          Expanded(child: _number('Duration goal (min)', r.mf582GoalMinutes, 5, 600, 'mf582BalancedMinutes')),
          const SizedBox(width: 12),
          Expanded(
            child: DropdownButtonFormField<String>(
              key: ValueKey('w$window'),
              initialValue: ['7', '30', 'all', 'since'].contains(window) ? window : '30',
              decoration: const InputDecoration(labelText: 'Balance over'),
              items: const [
                DropdownMenuItem(value: '7', child: Text('Last 7 days')),
                DropdownMenuItem(value: '30', child: Text('Last 30 days')),
                DropdownMenuItem(value: 'all', child: Text('All time')),
                DropdownMenuItem(value: 'since', child: Text('From a date')),
              ],
              onChanged: (v) {
                if (v != null) _set('mf582BalanceWindow', v);
              },
            ),
          ),
        ]),
      // Website v587: every system can count from a date you pick.
      if (sys == 'current' || sys == 'catchup' || window == 'since') _since(context, r),
      const Divider(height: 28),
      const Text('Categories that count as one', style: TextStyle(fontWeight: FontWeight.w800)),
      Text('Two or more categories share one turn and are balanced together. Works with every system and with Category Classes.',
          style: dim),
      if (_saved.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('None yet.', style: dim)),
      for (final g in _saved)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.join_inner_rounded),
          title: Text(jsStr(g['name']).isEmpty ? 'Group' : jsStr(g['name'])),
          subtitle: Text([for (final id in asList(g['categoryIds'])) names[jsStr(id)] ?? 'Removed category'].join(' + ')),
          trailing: IconButton(
            tooltip: 'Remove',
            icon: const Icon(Icons.close_rounded),
            onPressed: () => _set('mf582CategoryGroups', [for (final x in _saved) if (x['id'] != g['id']) x]),
          ),
        ),
      TextField(controller: _name, maxLength: 80, decoration: const InputDecoration(labelText: 'Group name, e.g. Shows', counterText: '')),
      const SizedBox(height: 8),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final c in widget.view.categories)
          FilterChip(
            label: Text(c.name),
            selected: _picked.contains(c.id),
            onSelected: taken.contains(c.id) ? null : (v) => setState(() => v ? _picked.add(c.id) : _picked.remove(c.id)),
          ),
      ]),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonalIcon(onPressed: _addGroup, icon: const Icon(Icons.join_inner_rounded), label: const Text('Count as one')),
      ),
    ]);
  }
}
