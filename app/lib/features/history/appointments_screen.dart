import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart' show dayStart;
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/therapy.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/pick_time.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../tasks/labels.dart' show clock;
import '../therapy/session_sheet.dart';
import '../today/today.dart';
import 'form_sheet.dart';
import 'labels.dart';
import 'prep_screen.dart';

String apptWhen(DateTime at) => '${dateLabel(_day(at))} ·\u00a0${clock(at.hour * 60 + at.minute)}';

String _day(DateTime at) => '${at.year}-${_two(at.month)}-${_two(at.day)}';

String _two(int n) => n.toString().padLeft(2, '0');

class AppointmentsScreen extends StatefulWidget {
  const AppointmentsScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<AppointmentsScreen> createState() => _AppointmentsScreenState();
}

class _AppointmentsScreenState extends State<AppointmentsScreen> {
  List<Appointment>? _appts;
  DateTime? _from;
  var _on = true;
  // null heißt Bereich aus, sonst die Stunden mit Rückblick
  Set<String>? _reviewed;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  var _opening = false;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await db.prefs();
    final today = await db.today();
    final appts = await db.liveAppointments();
    final sessions = prefs.sessionOn ? await db.pastSessions(DateTime.now()) : null;
    if (!mounted) return;
    setState(() {
      _on = prefs.apptsOn;
      _appts = appts;
      _from = dayStart(today, prefs.dayStartMin);
      _reviewed = sessions == null
          ? null
          : {
              for (final (a, review) in sessions)
                if (review != null) a.id,
            };
    });
  }

  Future<void> _review(Appointment a) async {
    if (_opening) return;
    _opening = true;
    await showSessionSheet(context, db, a, onUndo: _load);
    _opening = false;
    await _load();
  }

  Future<void> _switch(bool on) async {
    await db.savePrefs(SettingsCompanion(apptsOn: Value(on)));
    await _load();
  }

  Future<void> _add([Appointment? last]) async {
    final edited = await showAppointmentSheet(context, db, last: last);
    await _load();
    if (edited != null && mounted) await openPrep(context, db, edited.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final appts = _appts;
    final from = _from;
    final coming = [
      for (final a in appts ?? const <Appointment>[])
        if (!a.at.isBefore(from!)) a,
    ];
    final past = [
      for (final a in (appts ?? const <Appointment>[]).reversed)
        if (a.at.isBefore(from!)) a,
    ];

    final now = DateTime.now();
    // steht schon ein späterer mit demselben Titel da, ist nichts mehr zu tun
    bool latest(Appointment a) => !appts!.any((b) => b.title == a.title && b.at.isAfter(a.at));

    Widget card(Appointment a, {bool soft = false}) {
      final reviewable = _reviewed != null && a.kind == ApptKind.therapy && !a.at.isAfter(now);
      return _ApptCard(
        key: ValueKey(a.id),
        appt: a,
        soft: soft,
        // morgen früh beginnt der nächste App-Tag
        due: !soft && a.at.isBefore(DateTime(from!.year, from.month, from.day + 1, from.hour, from.minute)),
        reviewed: _reviewed?.contains(a.id) ?? false,
        onReview: reviewable ? () => _review(a) : null,
        onNext: !a.at.isAfter(now) && latest(a) ? () => _add(a) : null,
        onTap: () async {
          await openPrep(context, db, a.id);
          await _load();
        },
      );
    }

    return SectionPage(
      title: apptsHeading,
      photo: 'termine',
      line: switch (coming.firstOrNull) {
        _ when appts == null => null,
        _ when !_on => 'Aus',
        _ when appts.isEmpty => noAppts,
        null => noAppt,
        final next => 'Nächster: ${apptWhen(next.at)}',
      },
      children: [
        if (appts != null && !_on) AreaRow(name: apptsHeading, off: apptsOff, on: false, onChanged: _switch),
        if (appts != null && _on) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              child: FilledButton.icon(
                onPressed: _add,
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Termin'),
              ),
            ),
          ),
          if (coming.isNotEmpty) ...[const Heading('Kommende', padding: groupHeading), for (final a in coming) card(a)],
          if (past.isNotEmpty) ...[
            const Heading('Vergangene', padding: groupHeading),
            for (final a in past) card(a, soft: true),
          ],
        ],
      ],
    );
  }
}

class _ApptCard extends StatelessWidget {
  const _ApptCard({
    super.key,
    required this.appt,
    required this.soft,
    required this.due,
    required this.reviewed,
    required this.onReview,
    required this.onNext,
    required this.onTap,
  });

  final Appointment appt;
  final bool soft;
  final bool due;
  final bool reviewed;
  // null, wenn es für diesen Termin keinen Rückblick gibt
  final VoidCallback? onReview;
  // null, solange der Termin noch kommt oder der nächste schon dasteht
  final VoidCallback? onNext;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Theme.of(context).textTheme.bodySmall!;
    return Panel(
      due: due,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (roomForSymbol(context)) ...[
                Symbol(
                  switch (appt.kind) {
                    ApptKind.psychiatry => Sym.doctor,
                    ApptKind.therapy => Sym.therapy,
                    ApptKind.other => Sym.appt,
                  },
                  size: 34,
                  ink: soft ? p.inkSoft : p.ink,
                  spark: soft ? p.chip : apricot,
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(appt.title, style: cardTitle(context).copyWith(color: soft ? p.inkSoft : null)),
                    const SizedBox(height: 2),
                    Text(apptWhen(appt.at), style: small.copyWith(color: due ? p.playerSoft : p.inkSoft)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: due ? p.playerSoft : p.inkSoft),
            ],
          ),
          if (onReview != null || onNext != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (onReview != null)
                    OutlinedButton.icon(
                      key: ValueKey('session-${appt.id}'),
                      onPressed: onReview,
                      icon: Icon(reviewed ? Icons.check_rounded : Icons.edit_rounded, size: iconSize(context)),
                      label: Text(
                        sessionHeading,
                        semanticsLabel: '$sessionHeading, ${apptWhen(appt.at)}${reviewed ? ', eingetragen' : ''}',
                      ),
                    ),
                  if (onNext != null)
                    OutlinedButton.icon(
                      onPressed: onNext,
                      icon: Icon(Icons.event_repeat_rounded, size: iconSize(context)),
                      label: Text('Nächster Termin', semanticsLabel: 'Nächster Termin, ${appt.title}'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// last ist der vorige Termin, von ihm kommen Titel, Art und Uhrzeit
Future<Edited?> showAppointmentSheet(
  BuildContext context,
  AppDb db, {
  Appointment? appt,
  Appointment? last,
  String? title,
}) => showModalBottomSheet<Edited>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _AppointmentSheet(db: db, appt: appt, last: last, title: title),
);

class _AppointmentSheet extends StatefulWidget {
  const _AppointmentSheet({required this.db, this.appt, this.last, this.title});

  final AppDb db;
  final Appointment? appt;
  final Appointment? last;
  final String? title;

  @override
  State<_AppointmentSheet> createState() => _AppointmentSheetState();
}

class _AppointmentSheetState extends State<_AppointmentSheet> {
  late final _from = widget.appt ?? widget.last;
  late final _title = TextEditingController(text: _from?.title ?? widget.title);
  late final String _firstTitle;
  late final _firstAt =
      widget.appt?.at ??
      switch (widget.last) {
        final last? => _weekOn(last.at),
        null => _nextFullHour(),
      };
  late DateTime _at = _firstAt;
  // solange nichts gewählt ist, folgt die Art dem Titel
  late ApptKind? _picked = _from?.kind;
  var _busy = false;
  var _failed = false;

  ApptKind get _kind => _picked ?? apptKind(title: _title.text);

  @override
  void initState() {
    super.initState();
    _firstTitle = _title.text;
    _title.addListener(() => setState(() {}));
  }

  // liegt die Woche danach auch schon zurück, der nächste gleiche Wochentag
  static DateTime _weekOn(DateTime last) {
    final now = DateTime.now();
    var at = last;
    do {
      at = DateTime(at.year, at.month, at.day + 7, at.hour, at.minute);
    } while (at.isBefore(now));
    return at;
  }

  static DateTime _nextFullHour() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day, now.hour + 1);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await pickDate(
      context,
      from: _at,
      first: DateTime(now.year - 1),
      last: DateTime(now.year + 2),
      help: 'Termin am',
    );
    if (picked == null) return;
    setState(() => _at = DateTime(picked.year, picked.month, picked.day, _at.hour, _at.minute));
  }

  Future<void> _pickTime() async {
    final picked = await pickTime(context, from: TimeOfDay.fromDateTime(_at), help: 'Termin um');
    if (picked == null) return;
    setState(() => _at = DateTime(_at.year, _at.month, _at.day, picked.hour, picked.minute));
  }

  Future<void> _save() => _write('Termin nicht gespeichert', () async {
    final id = await widget.db.saveAppointment(id: widget.appt?.id, title: _title.text.trim(), at: _at, kind: _kind);
    return (id: id, deleted: false);
  });

  Future<void> _delete() => _write('Termin nicht gelöscht', () async {
    await widget.db.deleteAppointment(widget.appt!.id);
    return (id: widget.appt!.id, deleted: true);
  });

  Future<void> _write(String what, Future<Edited> Function() write) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final edited = await write();
      if (mounted) closeRoute<Edited>(context, edited);
    } catch (e) {
      logCause(what, e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final ready = _title.text.trim().isNotEmpty && !_busy;
    return FormSheet(
      changed: _title.text != _firstTitle || _at != _firstAt || _picked != _from?.kind,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: ready ? _save : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(widget.appt == null ? 'Neuer Termin' : 'Termin ändern', style: type.headlineSmall),
        ),
        const Heading('Titel'),
        FillChips(names: apptTitles, text: _title),
        Semantics(
          label: 'Titel',
          child: TextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'z. B. Hausarzt'),
          ),
        ),
        const Heading('Art'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: kind, value: name) in apptKindNames.entries)
              ChoiceChip(label: Text(name), selected: _kind == kind, onSelected: (_) => setState(() => _picked = kind)),
          ],
        ),
        const Heading('Wann'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(onPressed: _pickDay, child: Text(dateLabel(_day(_at)))),
            OutlinedButton(onPressed: _pickTime, child: Text(clock(_at.hour * 60 + _at.minute))),
          ],
        ),
        if (widget.appt != null) ...[
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.delete_outline_rounded),
              label: const Text('Termin löschen'),
            ),
          ),
        ],
      ],
    );
  }
}
