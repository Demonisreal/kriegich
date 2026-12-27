import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart' show DayEvent, dayStart;
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/trips.dart';
import '../../theme.dart';
import '../tasks/labels.dart' show clock;
import 'today.dart' show nextDay;

enum OwnKind { appt, trip }

typedef Own = ({OwnKind kind, String id, DateTime at, String title});

// ein eigener Termin hat kein Ende, der Rückblick auf die Stunde fragt auch erst danach
const _ownLength = Duration(hours: 1);
const _shownItems = 3;

class DayItem {
  const DayItem({this.at, this.end, required this.title, this.own, this.event, this.late = false});

  // null: den ganzen Tag
  final DateTime? at;
  final DateTime? end;
  final String title;
  final Own? own;
  final DayEvent? event;
  // seit gestern, dann zählt das Ende
  final bool late;

  bool over(DateTime now) => end != null && !end!.isAfter(now);

  String? get when => late
      ? 'bis ${_clock(end!)}'
      : at == null
      ? null
      : _clock(at!);

  // Vergangene Wege zeigt „Losgehen“ nicht mehr
  bool opens(DateTime now) => own != null && (own!.kind != OwnKind.trip || own!.at.isAfter(now));
}

String _clock(DateTime t) => clock(t.hour * 60 + t.minute);

final _gaps = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

// nur ganze Wörter: „OP“ steckt nicht in „Shopping“
bool _sameTitle(String a, String b) {
  String words(String title) => ' ${title.toLowerCase().split(_gaps).where((w) => w.isNotEmpty).join(' ')} ';
  final (one, two) = (words(a), words(b));
  if (one.trim().isEmpty || two.trim().isEmpty) return false;
  return one.contains(two) || two.contains(one);
}

bool _same(Own own, DateTime at, String title) => own.at.difference(at).inMinutes == 0 && _sameTitle(own.title, title);

// from und to sind die Grenzen des App-Tags
List<DayItem> agendaOf(List<DayEvent> events, List<Own> own, {required DateTime from, required DateTime to}) {
  final kept = <Own>[];
  for (final o in own) {
    if (!kept.any((k) => k.kind != o.kind && _same(k, o.at, o.title))) kept.add(o);
  }
  final left = [...events];
  final items = <DayItem>[];
  for (final o in kept) {
    final twins = left.where((e) => _same(o, e.start, e.title)).toList();
    left.removeWhere(twins.contains);
    final ends = [for (final e in twins) e.end]..sort();
    items.add(
      DayItem(at: o.at, end: ends.lastOrNull ?? o.at.add(_ownLength), title: o.title, own: o, event: twins.firstOrNull),
    );
  }
  for (final e in left) {
    final early = e.start.isBefore(from);
    final whole = early && e.end.isAfter(to);
    items.add(DayItem(at: whole ? null : e.start, end: e.end, title: e.title, event: e, late: early && !whole));
  }
  int rank(DayItem i) => i.at?.millisecondsSinceEpoch ?? 0;
  return items..sort((a, b) => rank(a) != rank(b) ? rank(a).compareTo(rank(b)) : a.title.compareTo(b.title));
}

// was in der App selbst angelegt ist, auch ohne Kalender; Termine zuerst, sie gewinnen gegen ihren Weg
Future<List<Own>> ownToday(AppDb db, Setting prefs, String day) async {
  final from = dayStart(day, prefs.dayStartMin);
  final to = dayStart(nextDay(day), prefs.dayStartMin);

  Future<List<Own>> read(bool on, Future<List<Own>> Function() rows) async {
    if (!on) return const [];
    try {
      return await rows();
    } catch (e) {
      logCause('Eigene Termine nicht geladen', e);
      return const [];
    }
  }

  final appts = await read(
    prefs.apptsOn,
    () async => [
      for (final a in await db.appointmentsOn(day, prefs.dayStartMin))
        (kind: OwnKind.appt, id: a.id, at: a.at, title: a.title),
    ],
  );
  final known = {for (final a in appts) a.id};
  return [
    ...appts,
    ...await read(
      prefs.tripsOn,
      () async => [
        for (final t in await db.tripsAfter(from.subtract(const Duration(seconds: 1))))
          if (t.at.isBefore(to) && !known.contains(t.appointmentId))
            (kind: OwnKind.trip, id: t.id, at: t.at, title: t.title),
      ],
    ),
  ];
}

// höchstens drei Termine, eigene öffnen sich; Farbe wie Fließtext, ohne Icon davor
class Agenda extends StatelessWidget {
  const Agenda({super.key, required this.items, required this.now, required this.onOpen, required this.onAll});

  // ohne vergangene
  final List<DayItem> items;
  final DateTime now;
  final ValueChanged<Own> onOpen;
  final VoidCallback onAll;

  static List<DayItem> shown(List<DayItem> items) => items.take(_shownItems).toList();

  @override
  Widget build(BuildContext context) {
    final more = items.length - _shownItems;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Termine heute',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in shown(items))
            _AgendaRow(item: item, onTap: item.opens(now) ? () => onOpen(item.own!) : null),
          if (more > 0)
            Transform.translate(
              // Textknöpfe haben 12 Innenabstand, so fluchtet er mit den Zeilen
              offset: const Offset(-12, 0),
              child: TextButton.icon(
                onPressed: onAll,
                icon: Icon(Icons.unfold_more_rounded, size: iconSize(context)),
                label: Text(
                  '+$more ${more == 1 ? 'weiterer' : 'weitere'}',
                  semanticsLabel: '$more ${more == 1 ? 'weiterer Termin' : 'weitere Termine'}, alle ansehen',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AgendaRow extends StatelessWidget {
  const _AgendaRow({required this.item, this.over = false, this.maxLines = 3, required this.onTap});

  final DayItem item;
  final bool over;
  final int? maxLines;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final when = item.when;
    final title = item.title.trim().isEmpty ? 'Termin' : item.title.trim();
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: onTap == null ? 36 : 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    if (when != null) ...[
                      TextSpan(
                        text: when,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const TextSpan(text: '\u00a0\u00a0'),
                    ],
                    TextSpan(text: title),
                  ],
                ),
                style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: over ? p.inkSoft : null),
                maxLines: maxLines,
                overflow: maxLines == null ? null : TextOverflow.ellipsis,
              ),
            ),
            if (onTap != null) Icon(Icons.chevron_right_rounded, color: p.inkSoft),
          ],
        ),
      ),
    );
    return Semantics(
      container: true,
      button: onTap != null,
      label: [?when, title].join(' ') + (over ? ', vorbei' : ''),
      onTap: onTap,
      excludeSemantics: true,
      child: onTap == null
          ? row
          : InkWell(onTap: onTap, borderRadius: const BorderRadius.all(Radius.circular(8)), child: row),
    );
  }
}

// alle Termine des Tages, auch die vergangenen; zurück kommt der angetippte eigene
Future<Own?> showAgenda(BuildContext context, List<DayItem> items, DateTime now) => showModalBottomSheet<Own>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(header: true, child: Text('Termine heute', style: Theme.of(sheet).textTheme.headlineSmall)),
          const SizedBox(height: 8),
          for (final item in items)
            _AgendaRow(
              item: item,
              over: item.over(now),
              maxLines: null,
              onTap: item.opens(now) ? () => Navigator.pop(sheet, item.own) : null,
            ),
        ],
      ),
    ),
  ),
);
