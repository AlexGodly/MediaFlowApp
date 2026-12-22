// 12.1.0: the update popup and Settings → Updates.

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config.dart';
import '../platform/updater.dart';
import 'theme.dart';
import 'widgets.dart';

/// What's new, and one tap to update.
Future<void> showUpdatePopup(BuildContext context) async {
  final u = Updater.instance;
  if (u.popupOpen) return;
  u.popupOpen = true;
  try {
    await showDialog<void>(context: context, builder: (c) => const _UpdateDialog());
  } finally {
    u.popupOpen = false;
    u.popupShown = true;
  }
}

String _plainNotes(String notes) => notes.replaceAll(RegExp(r'[#*`>]'), '').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Updater.instance,
        builder: (c, _) {
          final u = Updater.instance;
          final busy = u.progress != null;
          return AlertDialog(
            title: const Text('Update available', style: TextStyle(fontWeight: FontWeight.w900)),
            content: SizedBox(
              width: 480,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(u.latestName, style: TextStyle(color: MF.accent, fontWeight: FontWeight.w800, fontSize: 16)),
                Text('You have $kAppVersionLabel', style: TextStyle(color: MF.textDim, fontSize: 12)),
                const SizedBox(height: 10),
                if (u.notes.trim().isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: SingleChildScrollView(child: Text(_plainNotes(u.notes), style: TextStyle(color: MF.textDim, fontSize: 13))),
                  ),
                const SizedBox(height: 10),
                _Progress(u: u),
                const SizedBox(height: 8),
                Text('${u.actionHelp} This shows again until you update; change it in Settings → Updates.',
                    style: TextStyle(color: MF.textDim, fontSize: 11)),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Later')),
              FilledButton(onPressed: busy ? null : u.update, child: Text(u.actionLabel)),
            ],
          );
        },
      );
}

class _Progress extends StatelessWidget {
  const _Progress({required this.u});
  final Updater u;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (u.progress != null) ...[
          LinearProgressIndicator(value: u.progress! / 100, minHeight: 6),
          const SizedBox(height: 4),
          Text('Downloading… ${u.progress}%', style: TextStyle(color: MF.textDim, fontSize: 12)),
        ],
        if (u.status.isNotEmpty) Text(u.status, style: const TextStyle(fontWeight: FontWeight.w700)),
        if (u.installError.isNotEmpty) ...[
          Text(u.installError, style: const TextStyle(color: MF.bad)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => launchUrl(Uri.parse(u.url.isNotEmpty ? u.url : 'https://github.com/AlexGodly/MediaFlowApp/releases/latest'),
                  mode: LaunchMode.externalApplication),
              child: const Text('Open the download page'),
            ),
          ),
        ],
      ]);
}

/// Settings → Updates.
class UpdateSettings extends StatelessWidget {
  const UpdateSettings({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Updater.instance,
        builder: (context, _) {
          final u = Updater.instance;
          final last = u.lastChecked;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('MediaFlow app $kAppVersionLabel'),
              subtitle: Text(u.message ??
                  (u.available
                      ? 'Newer version available: ${u.latestName}'
                      : last == null
                          ? 'Not checked yet'
                          : 'Checked ${MaterialLocalizations.of(context).formatShortDate(last)} '
                              '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(last))}')),
              trailing: u.checking
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : FilledButton.tonal(onPressed: () => u.check(), child: const Text('Check')),
            ),
            if (u.available) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(spacing: 8, runSpacing: 6, children: [
                  FilledButton.icon(
                    onPressed: u.progress != null ? null : u.update,
                    icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                    label: Text('${u.actionLabel} · ${u.latestName}'),
                  ),
                  TextButton(onPressed: () => showUpdatePopup(context), child: const Text("What's new")),
                ]),
              ),
              Padding(padding: const EdgeInsets.only(top: 4), child: Text(u.actionHelp, style: TextStyle(color: MF.textDim, fontSize: 12))),
              _Progress(u: u),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: u.popupOn,
              onChanged: (v) => u.setOptions(popup: v),
              title: const Text('Show the update popup'),
              subtitle: const Text('On launch and after each check, until you update'),
            ),
            if (u.kind == UpdateKind.android)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: u.autoUpdate,
                onChanged: (v) => u.setOptions(auto: v),
                title: const Text('Update automatically'),
                subtitle: const Text('Downloads a new version by itself and opens the installer'),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Check for updates'),
              trailing: CompactDropdown<int>(
                value: kUpdateEvery.any((e) => e.$1 == u.every) ? u.every : 0,
                items: kUpdateEvery,
                onChanged: (v) => u.setOptions(everyMinutes: v),
              ),
            ),
          ]);
        },
      );
}
