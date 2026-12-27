import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/db.dart';
import '../../theme.dart';
import 'missing.dart';

const _local = 'lokal';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key, required this.db, required this.calendars});

  final AppDb db;
  final Calendars calendars;

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  // null, bis der gespeicherte Stand da ist
  bool? _on;
  final _read = <String>{};
  String? _target;
  final _words = TextEditingController();
  var _savedWords = '';
  // gespeichert wird beim Verlassen des Felds, nicht bei jedem Tastendruck
  late final FocusNode _wordsFocus = FocusNode()
    ..addListener(() {
      if (!_wordsFocus.hasFocus) _saveWords();
    });
  bool? _allowed;
  List<Cal>? _cals;
  // wer aus den Android-Einstellungen zurückkommt, soll den neuen Stand sehen
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _load();
    _life = AppLifecycleListener(onResume: _check);
  }

  @override
  void dispose() {
    _life.dispose();
    _saveWords();
    _wordsFocus.dispose();
    _words.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await widget.db.prefs();
    if (!mounted) return;
    setState(() {
      _on = prefs.calendarOn;
      _read.addAll(readIds(prefs));
      _target = prefs.targetCalendarId;
      _words.text = _savedWords = prefs.calKeywords;
    });
    await _check();
  }

  void _saveWords() {
    if (_words.text == _savedWords) return;
    _savedWords = _words.text;
    widget.db.savePrefs(SettingsCompanion(calKeywords: Value(_savedWords)));
  }

  // erst wenn der Bereich an ist, sonst fragte schon das Öffnen den Kalender ab
  Future<void> _check() async {
    if (_on != true) return;
    final allowed = await widget.calendars.permitted();
    final cals = allowed ? await widget.calendars.list() : null;
    if (!mounted) return;
    setState(() {
      _allowed = allowed;
      _cals = cals;
    });
  }

  Future<void> _switch(bool on) async {
    setState(() => _on = on);
    await widget.db.savePrefs(SettingsCompanion(calendarOn: Value(on)));
    if (on && !await widget.calendars.permitted()) await widget.calendars.requestPermission();
    await _check();
  }

  void _pickRead(String id, bool on) {
    setState(() => on ? _read.add(id) : _read.remove(id));
    widget.db.savePrefs(SettingsCompanion(readCalendarIds: Value(jsonEncode(_read.toList()))));
  }

  Future<void> _pickTarget(String picked) async {
    final id = switch (picked) {
      '' => null,
      _local => await ensureLocalCalendar(widget.calendars),
      _ => picked,
    };
    if (mounted) setState(() => _target = id);
    await widget.db.savePrefs(SettingsCompanion(targetCalendarId: Value(id)));
    // ein eben angelegter „Kriegich“-Kalender soll gleich in der Liste stehen
    if (picked == _local) await _check();
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final on = _on;
    return Scaffold(
      appBar: AppBar(title: const Text('Kalender')),
      body: on == null
          ? null
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: on,
                  onChanged: _switch,
                  title: Text('Kalender in Kriegich', style: type.titleMedium),
                  subtitle: Text(
                    'Aus heißt: keine Termine in Heute, Erinnerungen ohne Rücksicht auf Termine, '
                    'und schon eingetragene Termine werden entfernt.',
                    style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                  ),
                ),
                if (on)
                  if (_allowed == false)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Missing(
                        text: 'Kriegich darf deinen Kalender nicht lesen. Ohne das stehen keine Termine in Heute.',
                        onOpen: widget.calendars.openSettings,
                      ),
                    )
                  else if (_cals case final cals?)
                    _CalendarPicks(
                      cals: cals,
                      read: _read,
                      target: _target,
                      words: _words,
                      wordsFocus: _wordsFocus,
                      onRead: _pickRead,
                      onTarget: _pickTarget,
                    ),
              ],
            ),
    );
  }
}

class _CalendarPicks extends StatelessWidget {
  const _CalendarPicks({
    required this.cals,
    required this.read,
    required this.target,
    required this.words,
    required this.wordsFocus,
    required this.onRead,
    required this.onTarget,
  });

  final List<Cal> cals;
  final Set<String> read;
  final String? target;
  final TextEditingController words;
  final FocusNode wordsFocus;
  final void Function(String id, bool on) onRead;
  final ValueChanged<String> onTarget;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    // der eigene Kalender steht als „lokal: schritt“ unten, Termine darin sind ohnehin die eigenen
    final others = cals.where((c) => !c.isSchritt).toList();
    final schritt = cals.where((c) => c.isSchritt).firstOrNull?.id;
    Widget? account(Cal c) => c.account.isEmpty || c.account == c.name ? null : Text(c.account, style: note);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text('Termine lesen aus', style: type.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Diese Termine stehen in Heute, und während eines Termins kommen keine Erinnerungen an Aufgaben.',
          style: note,
        ),
        if (others.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('Auf diesem Handy gibt es noch keinen Kalender.', style: type.bodyLarge),
          ),
        for (final c in others)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: read.contains(c.id),
            onChanged: (on) => onRead(c.id, on!),
            title: Text(c.name, style: type.bodyLarge),
            subtitle: account(c),
          ),
        const SizedBox(height: 16),
        Text('Aufgaben eintragen in', style: type.titleMedium),
        RadioGroup<String>(
          groupValue: target == null
              ? ''
              : target == schritt
              ? _local
              : target!,
          onChanged: (picked) => onTarget(picked!),
          child: Column(
            children: [
              RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.trailing,
                value: '',
                title: Text('Nicht eintragen', style: type.bodyLarge),
              ),
              for (final c in others)
                if (c.writable)
                  RadioListTile<String>(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.trailing,
                    value: c.id,
                    title: Text(c.name, style: type.bodyLarge),
                    subtitle: account(c),
                  ),
              RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.trailing,
                value: _local,
                title: Text('lokal: Kriegich', style: type.bodyLarge),
                subtitle: Text('Nur auf diesem Handy, ohne Abgleich mit Google.', style: note),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Eingetragen werden Aufgaben mit Uhrzeit, bei denen „Im Kalender eintragen“ an ist, mit ihrem Titel. '
          'In einem Google-Kalender liegen sie damit auch bei Google.',
          style: note,
        ),
        const SizedBox(height: 16),
        Text('Stichwörter für Arzttermine', style: type.titleMedium),
        const SizedBox(height: 8),
        Semantics(
          container: true,
          label: 'Stichwörter für Arzttermine',
          child: TextField(
            controller: words,
            focusNode: wordsFocus,
            textCapitalization: TextCapitalization.sentences,
            // bricht in der Anzeige um, Enter schließt aber die Tastatur und speichert
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            maxLines: null,
            decoration: const InputDecoration(hintText: 'z. B. Arzt, Praxis'),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'Steht eins davon im Titel eines Termins, fragt Heute, ob du vorher Fragen aufschreiben willst. '
          'Mit Komma trennen.',
          style: note,
        ),
      ],
    );
  }
}
