import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/bath.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/bath.dart' show CareKind;
import '../../theme.dart';
import '../history/appointments_screen.dart' show showAppointmentSheet;
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart' show clock;
import '../today/today.dart' show dayAndMonth, daysBefore;
import '../today/track.dart' show TapPause;

String _weeks(int n) => n == 1 ? '1 Woche' : '$n Wochen';

// so lange wie „Später“ bei der Vorsorge
const quietDays = 30;

class BarberCard extends StatefulWidget {
  const BarberCard({
    super.key,
    required this.db,
    required this.barber,
    required this.today,
    required this.apptsOn,
    this.elapsed,
  });

  final AppDb db;
  final Barber barber;
  final String today;
  final bool apptsOn;
  final Duration Function()? elapsed;

  @override
  State<BarberCard> createState() => _BarberCardState();
}

class _BarberCardState extends State<BarberCard> {
  var _busy = false;
  late final _taps = TapPause(elapsed: widget.elapsed);

  AppDb get db => widget.db;
  Barber get barber => widget.barber;

  // ein zweiter Tipp merkte sich fürs Rückgängig schon den neuen Tag oder träfe den nachgerückten Knopf
  bool get _tooSoon => _busy || _taps.blocks('besuch', const Duration(milliseconds: 400));

  // die Seite kann über die Tagesgrenze offen gewesen sein, darum bekommt `ask` den Tag von jetzt
  Future<void> _save((SettingsCompanion, String) Function(String today) ask) async {
    if (_tooSoon) return;
    _busy = true;
    try {
      final (change, said) = ask(await db.today());
      final undo = await db.saveBarber(change);
      if (mounted) snack(context, said, undo: undo);
    } catch (e) {
      logCause('Friseur nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _was([String? day]) => _save(
    (today) => (SettingsCompanion(barberDay: Value(day ?? today)), 'Eingetragen: ${dayAndMonth(day ?? today)}'),
  );

  Future<void> _notNow() =>
      _save((today) => (SettingsCompanion(barberQuiet: Value(daysBefore(today, -quietDays))), 'Gemerkt.'));

  Future<void> _every(int weeks) async {
    try {
      await db.savePrefs(SettingsCompanion(barberWeeks: Value(weeks)));
    } catch (e) {
      logCause('Abstand nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _otherDay() async {
    if (_tooSoon) return;
    final today = widget.today;
    final picked = await showDatePicker(
      context: context,
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      initialDate: DateTime.parse(barber.last ?? today),
      firstDate: DateTime.parse(daysBefore(barber.last ?? today, 730)),
      lastDate: DateTime.parse(today),
      helpText: 'Zuletzt beim Friseur',
    );
    if (picked != null && mounted) await _was(picked.toIso8601String().substring(0, 10));
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final care = barber.care;
    final last = barber.last;
    final today = widget.today;
    return SectionCard(
      heading: 'Friseur',
      children: [
        if (care.kind == CareKind.ask) ...[
          Text('Warst du am ${dayAndMonth(care.day!)} da?', style: type.titleMedium),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => _was(care.day!),
                icon: Icon(Icons.check_rounded, size: iconSize(context)),
                label: const Text('Ja'),
              ),
              OutlinedButton.icon(
                onPressed: () => _save((_) => (SettingsCompanion(barberAsked: Value(care.day)), 'Gemerkt.')),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: const Text('Nein'),
              ),
            ],
          ),
        ] else ...[
          Text(switch (last) {
            null => 'Noch kein Besuch eingetragen.',
            _ when last == today => 'Zuletzt heute',
            _ => 'Zuletzt am ${dayAndMonth(last)}',
          }, style: type.bodyLarge),
          if (switch (care.kind) {
                CareKind.later => 'Wäre ab ${dayAndMonth(care.day!)} wieder dran.',
                CareKind.due => barber.quiet == null ? 'Wäre jetzt dran.' : 'Ruhig bis ${dayAndMonth(barber.quiet!)}.',
                CareKind.booked =>
                  'Termin ${care.day == today ? 'heute' : 'am ${dayAndMonth(care.day!)}'}, '
                      '${clock(barber.at!.hour * 60 + barber.at!.minute)}.',
                _ => null,
              }
              case final line?)
            Text(line, style: type.titleMedium),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (last != today)
                OutlinedButton.icon(
                  onPressed: _was,
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('War heute da'),
                ),
              OutlinedButton.icon(
                onPressed: _otherDay,
                icon: Icon(Icons.calendar_month_rounded, size: iconSize(context)),
                label: const Text('Anderer Tag'),
              ),
              if (widget.apptsOn && care.kind != CareKind.booked)
                OutlinedButton.icon(
                  onPressed: () => showAppointmentSheet(context, db, title: 'Friseur'),
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Termin eintragen'),
                ),
              if (care.kind == CareKind.due && barber.quiet == null)
                OutlinedButton.icon(
                  onPressed: _notNow,
                  icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
                  label: const Text('Gerade nicht'),
                ),
            ],
          ),
        ],
        const SizedBox(height: 4),
        Text('Alle', style: type.labelMedium!.copyWith(color: Palette.of(context).inkSoft)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final n in const [4, 6, 8, 12])
              PickChip(_weeks(n), selected: barber.weeks == n, onSelected: (_) => _every(n)),
          ],
        ),
        CountStepper(
          label: 'Abstand',
          count: barber.weeks,
          min: 1,
          max: 26,
          text: _weeks,
          lessTip: 'Eine Woche weniger',
          moreTip: 'Eine Woche mehr',
          onChanged: _every,
        ),
      ],
    );
  }
}
