import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/naps.dart';
import '../../theme.dart';
import '../../watch/watch.dart';
import '../history/charts.dart';
import '../pulse/labels.dart' show beatAsleep, looseWatch, oxygenAsleep;
import '../settings/watch_panel.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show dateLabel, daysBefore;
import '../today/track.dart';
import 'labels.dart';

const _tabular = [FontFeature.tabularFigures()];
const _atOnce = 7;

class LastNight extends StatelessWidget {
  const LastNight(
    this.slept, {
    super.key,
    required this.day,
    required this.onOpen,
    required this.onNaps,
    this.watch,
    required this.onFetch,
    this.bpm,
    this.oxygen,
  });

  final SleptDay? slept;
  final String day;
  final VoidCallback onOpen;
  final ValueChanged<SleptDay> onNaps;
  final Watch? watch;
  final VoidCallback onFetch;
  // beide null, solange die Zahlen ausgeblendet sind
  final int? bpm;
  final int? oxygen;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final s = slept;
    final n = s?.night;
    final napped = s != null && s.naps.isNotEmpty;
    return SectionCard(
      heading: lastNightHeading,
      children: [
        if (n == null) ...[
          if (napped) Text(napsOnly(s), style: type.headlineSmall!.copyWith(fontFeatures: _tabular)),
          Text(nightMissing, style: type.bodyLarge),
        ] else
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(longText(n.minutes), style: type.displaySmall!.copyWith(fontFeatures: _tabular)),
              if (nightSpan(n) case final span?) ...[
                const SizedBox(height: 4),
                Text(span, style: type.titleMedium!.copyWith(fontFeatures: _tabular)),
              ],
              const SizedBox(height: 2),
              Text(
                [?awakeText(n.awakeMin), sourceText(n.source)].join(roomForSymbol(context) ? ' · ' : '\n'),
                style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
              ),
              if (bpm != null || oxygen != null) ...[
                const SizedBox(height: 8),
                if (bpm case final bpm?) Text(beatAsleep(bpm), style: type.bodyLarge),
                if (oxygen case final percent?) Text(oxygenAsleep(percent), style: type.bodyLarge),
                const SizedBox(height: 2),
                Text(looseWatch, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
              ],
              if (napped) ...[const SizedBox(height: 8), Text(napsBeside(s), style: type.bodyLarge)],
            ],
          ),
        if (watch case final watch?) _FromWatch(watch, missing: n == null ? day : null, onFetch: onFetch),
        Align(
          alignment: Alignment.centerLeft,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onOpen,
                icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                label: Text(n == null ? addNight : changeNight),
              ),
              if (napped)
                OutlinedButton.icon(
                  onPressed: () => onNaps(s),
                  icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
                  label: const Text(seeNaps),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _FromWatch extends StatelessWidget {
  const _FromWatch(this.watch, {required this.missing, required this.onFetch});

  final Watch watch;
  // der Tag der letzten Nacht, wenn sie nicht dasteht
  final String? missing;
  final VoidCallback onFetch;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: watch,
    builder: (context, _) {
      if (watch.possible) {
        return Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: onFetch,
            icon: Icon(Icons.watch_rounded, size: iconSize(context)),
            label: const Text(fetchNights),
          ),
        );
      }
      if (watch.failed || watch.state != HealthState.ready || watch.last == null) {
        return WatchPanel(watch, padding: EdgeInsets.zero);
      }
      // die hat Mika gelöscht, die Uhr bringt sie nicht wieder
      if (missing != null && watch.last!.day == missing) return const SizedBox.shrink();
      return Text(
        missing == null ? watchAlone : watchLater(watch.last!.day),
        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
      );
    },
  );
}

// die letzten sieben oder dreißig Nächte, nights braucht mindestens eine
class NightsPart extends StatefulWidget {
  const NightsPart(this.nights, {super.key, required this.day, required this.onNight});

  final Map<String, SleptDay> nights;
  final String day;
  final ValueChanged<SleptDay> onNight;

  @override
  State<NightsPart> createState() => _NightsPartState();
}

class _NightsPartState extends State<NightsPart> {
  var _span = 7;
  var _all = false;

  @override
  Widget build(BuildContext context) {
    final days = [for (var back = _span - 1; back >= 0; back--) daysBefore(widget.day, back)];
    final slept = [
      for (final d in days)
        if (widget.nights[d] case SleptDay(night: _?, :final minutes)) minutes else null,
    ];
    final shown = [for (final d in days.reversed) ?widget.nights[d]];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final n in const [7, 30])
                ChoiceChip(
                  label: Text('$n Nächte'),
                  selected: n == _span,
                  onSelected: (_) => setState(() {
                    _span = n;
                    _all = false;
                  }),
                ),
            ],
          ),
        ),
        if (shown.isEmpty) const SoftNote(nothingInSeven),
        // ein einzelner Balken sagt nicht mehr als die Zahl
        if (slept.nonNulls.length > 1)
          _Curve(first: days.first, last: widget.day, slept: slept, napped: nappedDays(shown).isNotEmpty),
        if (shown.isNotEmpty) ...[
          const Heading(nightsHeading, padding: groupHeading),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final n in _all ? shown : shown.take(_atOnce))
                  NightRow(n, key: ValueKey(n.day), onTap: () => widget.onNight(n)),
                if (shown.length > _atOnce)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() => _all = !_all),
                        icon: Icon(
                          _all ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                          size: iconSize(context),
                        ),
                        label: Text(_all ? 'Weniger zeigen' : 'Alle ${shown.length} zeigen'),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _Curve extends StatelessWidget {
  const _Curve({required this.first, required this.last, required this.slept, required this.napped});

  final String first;
  final String last;
  // null auch an Tagen nur mit Nickerchen
  final List<int?> slept;
  final bool napped;

  @override
  Widget build(BuildContext context) {
    final known = slept.nonNulls.toList();
    final most = known.reduce(max);
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(averageText(known, napped: napped), style: cardTitle(context)),
          const SizedBox(height: 2),
          Text(
            nightsCounted(known.length, gaps: known.length < slept.length),
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
          ),
          const SizedBox(height: 14),
          Semantics(
            container: true,
            label: nightsSpoken(slept.length, known.length, known.reduce(min), most),
            child: Bars(
              first: first,
              last: last,
              // eine Nacht ganz ohne Schlaf bekommt einen Strich, sonst sähe sie wie eine Lücke aus
              values: [for (final m in slept) m == 0 && most > 0 ? 1 : m],
              height: 128,
            ),
          ),
        ],
      ),
    );
  }
}

class NightRow extends StatelessWidget {
  const NightRow(this.slept, {super.key, required this.onTap});

  final SleptDay slept;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final SleptDay(:day, :night, :naps, :minutes) = slept;
    final long = night == null ? napText(minutes) : longText(minutes);
    final span = night == null ? null : nightSpan(night);
    final source = night == null ? null : sourceText(night.source);
    final within = night == null || naps.isEmpty ? null : napsWithin(slept);
    // daneben bliebe bei großer Schrift für „Donnerstag“ zu wenig Platz
    final beside = roomForSymbol(context);
    return Semantics(
      container: true,
      button: true,
      label: [
        nightTo(day),
        if (night == null) napsOnly(slept) else ...[long, ?within, ?span, ?source],
        naps.isEmpty ? 'ändern' : 'ansehen',
      ].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: TrackRow(
        area: Area.koerper,
        cover: false,
        title: dateLabel(day),
        meta: night == null
            ? (beside ? 'Nur Nickerchen' : napsOnly(slept))
            : [
                [if (!beside) long, ?span, if (beside) ?source].join(' · '),
                // neben dem Nickerchen bliebe bei großer Schrift für die Quelle keine Zeile
                ?within ?? (beside ? null : source),
              ].join('\n'),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (beside) Text(long, style: Theme.of(context).textTheme.titleMedium!.copyWith(fontFeatures: _tabular)),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
          ],
        ),
        onTap: onTap,
      ),
    );
  }
}
