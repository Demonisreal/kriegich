import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/backup.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/passwords.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';

typedef WriteBackup = Future<File> Function(AppDb db, String password);
// false: das Teilen-Menü ging ohne Auswahl wieder zu
typedef ShareBackup = Future<bool> Function(File file);

Future<bool> _share(File file) async {
  final shared = await SharePlus.instance.share(
    ShareParams(files: [XFile(file.path, mimeType: 'application/octet-stream')]),
  );
  return shared.status != ShareResultStatus.dismissed;
}

Future<void> showBackupSheet(
  BuildContext context,
  AppDb db, {
  WriteBackup write = writeBackup,
  ShareBackup share = _share,
  Passwords passwords = const Passwords(),
}) async {
  final words = await loadWords();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _BackupSheet(db: db, words: newPassword(words), write: write, share: share, passwords: passwords),
  );
}

enum _Step { password, writing, failed, shared }

class _BackupSheet extends StatefulWidget {
  const _BackupSheet({
    required this.db,
    required this.words,
    required this.write,
    required this.share,
    required this.passwords,
  });

  final AppDb db;
  final String words;
  final WriteBackup write;
  final ShareBackup share;
  final Passwords passwords;

  @override
  State<_BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends State<_BackupSheet> {
  final _own = TextEditingController();
  var _ownOn = false;
  var _short = false;
  var _step = _Step.password;
  String? _kept;
  var _keeping = false;

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  String? _password() {
    final password = _ownOn ? _own.text.trim() : widget.words;
    if (longEnough(password)) return password;
    setState(() => _short = true);
    return null;
  }

  Future<void> _keep() async {
    final password = _password();
    if (password == null) return;
    // mit Uhrzeit, sonst überschreibt die zweite Sicherung am Tag das Passwort der ersten
    final name = 'Sicherung ${DateTime.now().toIso8601String().substring(0, 19).replaceFirst('T', ' ')}';
    setState(() => _keeping = true);
    var kept = _kept;
    try {
      if (await widget.passwords.save(name, password)) kept = 'Das Passwort liegt im Passwortmanager.';
    } on PlatformException {
      kept = 'Dein Passwortmanager hat das Passwort nicht angenommen. Kopier es und füg es dort ein.';
    }
    if (mounted) {
      setState(() {
        _kept = kept;
        _keeping = false;
      });
    }
  }

  Future<void> _copy() async {
    final password = _password();
    if (password == null) return;
    await widget.passwords.copy(password);
    if (mounted) setState(() => _kept = 'Kopiert.');
  }

  Future<void> _save() async {
    final password = _password();
    if (password == null) return;
    FocusScope.of(context).unfocus();
    setState(() => _step = _Step.writing);
    try {
      final file = await widget.write(widget.db, password);
      // ohne das Blatt wäre auch das Passwort schon weg
      if (!mounted) return;
      final shared = await widget.share(file);
      if (mounted) setState(() => _step = shared ? _Step.shared : _Step.password);
      if (!shared) return;
    } catch (_) {
      if (mounted) setState(() => _step = _Step.failed);
      return;
    }
    try {
      await widget.db.quietBackup(await widget.db.today());
    } catch (e) {
      // die Datei ist da, dann fragt „Heute“ eben früher wieder
      logCause('Sicherung nicht vermerkt', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    // auch solange der Passwortmanager offen ist, sonst passt das Passwort hinterher nicht zur Meldung
    final writing = _step == _Step.writing || _keeping;
    final shared = _step == _Step.shared;
    final hint = switch (_step) {
      _ when _short => 'Dein Passwort braucht mindestens $minPassword Zeichen.',
      _Step.writing => 'Die Sicherung wird geschrieben …',
      _Step.failed =>
        'Die Sicherung hat nicht geklappt. Deine Daten in Kriegich sind unverändert. Versuch es noch mal.',
      _Step.shared => 'Schau nach, ob die Datei angekommen ist. Das Passwort steht nur jetzt hier, hast du es notiert?',
      _Step.password => null,
    };

    return SaveScope(
      changed: _ownOn && !shared && _own.text.isNotEmpty,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(header: true, child: Text('Sicherung speichern', style: type.headlineSmall)),
              const SizedBox(height: 8),
              Text(
                'Schreib dieses Passwort auf oder leg es in deinen Passwortmanager. '
                'Ohne das Passwort lässt sich die Sicherung nicht öffnen. '
                'Fotos aus Nachweisen bleiben auf diesem Handy.',
                style: type.bodyLarge!.copyWith(color: p.inkSoft),
              ),
              const Heading('Passwort'),
              if (_ownOn)
                Semantics(
                  label: 'Eigenes Passwort',
                  child: TextField(
                    controller: _own,
                    enabled: !writing && !shared,
                    autofocus: true,
                    // sichtbar, ein Tippfehler machte die Sicherung sonst wertlos
                    keyboardType: TextInputType.visiblePassword,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => setState(() {
                      _short = false;
                      _kept = null;
                    }),
                    decoration: const InputDecoration(hintText: 'mindestens $minPassword Zeichen'),
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  decoration: BoxDecoration(color: p.chip, borderRadius: cardRadius),
                  child: SelectableText(widget.words, style: type.titleMedium),
                ),
              Wrap(
                spacing: 16,
                children: [
                  TextButton.icon(
                    onPressed: writing ? null : _keep,
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    icon: const Icon(Icons.key_rounded),
                    label: const Text('Im Passwortmanager speichern'),
                  ),
                  TextButton.icon(
                    onPressed: writing ? null : _copy,
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    icon: const Icon(Icons.copy_rounded),
                    label: const Text('Kopieren'),
                  ),
                ],
              ),
              if (_kept != null) Semantics(liveRegion: true, child: Text(_kept!, style: type.bodyLarge)),
              if (!shared)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: writing
                        ? null
                        : () => setState(() {
                            _ownOn = !_ownOn;
                            _short = false;
                            _kept = null;
                          }),
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    child: Text(_ownOn ? 'Sechs Wörter nehmen' : 'Eigenes Passwort nehmen'),
                  ),
                ),
              const SizedBox(height: 16),
              if (hint != null) ...[
                Semantics(liveRegion: true, child: Text(hint, style: type.bodyLarge)),
                const SizedBox(height: 12),
              ],
              FilledButton(
                onPressed: switch (_step) {
                  _ when writing => null,
                  _Step.shared => () => Navigator.pop(context),
                  _ => _save,
                },
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                child: Text(shared ? 'Notiert' : 'Speichern'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
