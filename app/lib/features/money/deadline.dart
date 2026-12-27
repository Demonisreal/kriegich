import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../notify/notifier.dart' show Notice, firstId;
import '../../src/rust/api/money.dart';
import '../../theme.dart';
import '../tasks/labels.dart' show daysFrom, inQuiet;
import 'amounts.dart';
import 'money.dart';

int daysLeft(Deadline next, DateTime now) => daysFrom(calendarDay(now), next.cancel.by!);

String deadlineText(Deadline next, DateTime now) {
  final today = calendarDay(now);
  final Deadline(:item, :cancel) = next;
  final by = nearDay(cancel.by!, today);
  return switch (cancel.renewsUntil) {
    null =>
      '${item.title}: Zum ${nearDay(cancel.ends!, today)} kündbar, wenn die Kündigung bis $by da ist. '
          'Danach geht es jeden Monat.',
    final until => '${item.title}: Kündigen geht bis $by, sonst läuft es bis ${nearDay(until, today)} weiter.',
  };
}

Future<void> planDeadline(BuildContext context, AppDb db, Deadline next) =>
    answerRow(context, 'Angelegt: ${cancelTitle(next.item)}', () => db.planCancel(next.item, next.cancel.by!));

Future<void> quietDeadline(BuildContext context, AppDb db, Deadline next) =>
    answerRow(context, 'Zu dieser Frist kommt nichts mehr.', () => db.keepContract(next.item.id, next.cancel.by!));

// context ist der der Seite, die Zeile ist gleich weg
Future<void> answerRow(BuildContext context, String text, Future<Undo> Function() write) async {
  try {
    final undo = await write();
    if (context.mounted) showDone(context, (text: text, undo: undo));
  } catch (e) {
    logCause('Frist nicht beantwortet', e);
    if (context.mounted) snack(context, notSaved);
  }
}

// Vorschlagszeile auf „Heute“, sieht aus wie die anderen dort
class DeadlineRow extends StatefulWidget {
  const DeadlineRow({super.key, required this.next, required this.now, required this.onPlan, required this.onDismiss});

  final Deadline next;
  final DateTime now;
  final VoidCallback onPlan;
  final VoidCallback onDismiss;

  @override
  State<DeadlineRow> createState() => _DeadlineRowState();
}

class _DeadlineRowState extends State<DeadlineRow> {
  // eben stand hier vielleicht noch eine andere Frage
  Timer? _settling = Timer(const Duration(milliseconds: 400), () {});

  @override
  void didUpdateWidget(DeadlineRow old) {
    super.didUpdateWidget(old);
    final (was, now) = (old.next, widget.next);
    if (was.item.id == now.item.id && was.cancel.by == now.cancel.by) return;
    // an derselben Stelle steht jetzt ein anderer Vertrag, ein Doppeltipp träfe ihn mit
    _settling?.cancel();
    _settling = Timer(const Duration(milliseconds: 400), () {});
  }

  @override
  void dispose() {
    _settling?.cancel();
    super.dispose();
  }

  void _tap(VoidCallback answer) {
    if (!(_settling?.isActive ?? false)) answer();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = deadlineText(widget.next, widget.now);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: () => _tap(widget.onPlan),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: Text('Als Aufgabe anlegen', semanticsLabel: 'Als Aufgabe anlegen, $text'),
              ),
              TextButton.icon(
                onPressed: () => _tap(widget.onDismiss),
                style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: Text('Nein danke', semanticsLabel: 'Nein danke, $text'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// weder Vertrag noch Betrag, die Leiste lesen auch andere
const deadlineNotice = (title: 'Eine Frist rückt näher.', body: 'Schau in Kriegich nach.');

const deadlinePayload = 'deadline';
const deadlineChannel = (id: 'deadlines', name: 'Fristen');
// Nummer im Tag, frei zwischen dem Fokus-Ping 888 und den Einnahmen ab 900
const _deadline = 890;
const _noon = 12 * 60;
const _horizonDays = 31;

DateTime _pingAt(String day, Setting prefs) {
  final d = DateTime.parse(day);
  final Setting(quietToMin: until) = prefs;
  if (!inQuiet(_noon, prefs)) return DateTime(d.year, d.month, d.day, 12);
  return DateTime(d.year, d.month, d.day + (until > _noon ? 0 : 1), 0, until);
}

// silent: Tage ohne Erinnerungen und seit wann, null heißt von Anfang an
List<DateTime> deadlineTimes({
  required List<MoneyItem> items,
  required Setting prefs,
  required Map<String, DateTime?> silent,
  required DateTime now,
}) {
  if (!prefs.moneyOn || !prefs.remindersOn) return const [];
  final today = calendarDay(now);
  final lastDays = [
    for (final m in items)
      if (triedRule(() => moneyCancel(contract: contractOf(m), today: today))
          case CancelInfo(kind: CancelKind.until, by: final by?) when by != m.keepUntil)
        by,
  ];
  return noonPings(
    (silent) => moneyPingDays(lastDays: lastDays, silent: silent),
    prefs: prefs,
    silent: silent,
    now: now,
  );
}

// auch der TÜV meldet sich so: mittags, außerhalb der Ruhezeit, nie an einem stillen Tag
List<DateTime> noonPings(
  List<String> Function(List<String> silent) rule, {
  required Setting prefs,
  required Map<String, DateTime?> silent,
  required DateTime now,
}) {
  final days = rule([
    // kam sie an dem Tag schon, rückt sie nicht noch einmal weiter
    for (final MapEntry(key: day, value: since) in silent.entries)
      if (since == null || since.isBefore(_pingAt(day, prefs))) day,
  ]);
  final last = DateTime(now.year, now.month, now.day + _horizonDays);
  return [
    for (final at in {for (final day in days) _pingAt(day, prefs)})
      if (at.isAfter(now) && at.isBefore(last)) at,
  ];
}

List<Notice> deadlineNotices(List<DateTime> times) => [
  for (final at in times)
    (
      id: firstId(calendarDay(at)) + _deadline,
      at: at,
      title: deadlineNotice.title,
      body: deadlineNotice.body,
      channel: deadlineChannel,
      payload: deadlinePayload,
    ),
];
