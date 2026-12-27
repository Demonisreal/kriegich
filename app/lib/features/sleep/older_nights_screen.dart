import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/month.dart' show monthOf;
import '../../data/naps.dart';
import '../../theme.dart';
import '../history/labels.dart' show monthLabel;
import '../shell/section_card.dart';
import 'labels.dart';
import 'nights_part.dart';

// alles, was auf der Seite „Schlaf“ aus den dreißig Nächten herausfällt
class OlderNightsScreen extends StatefulWidget {
  const OlderNightsScreen({super.key, required this.db, required this.until, required this.onNight});

  final AppDb db;
  final String until;
  final ValueChanged<SleptDay> onNight;

  @override
  State<OlderNightsScreen> createState() => _OlderNightsScreenState();
}

class _OlderNightsScreenState extends State<OlderNightsScreen> {
  // neueste zuerst
  List<SleptDay>? _nights;
  var _months = const <String, List<SleptDay>>{};
  var _failed = false;
  var _loads = 0;
  late final StreamSubscription<void> _entries;

  @override
  void initState() {
    super.initState();
    _entries = widget.db.entries.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    List<SleptDay>? nights;
    try {
      nights = (await widget.db.sleptBetween('', widget.until)).reversed.toList();
    } catch (e) {
      logCause('Ältere Nächte nicht geladen', e);
    }
    if (!mounted || mine != _loads) return;
    final months = <String, List<SleptDay>>{};
    for (final n in nights ?? const <SleptDay>[]) {
      (months[monthOf(n.day)] ??= []).add(n);
    }
    setState(() {
      _failed = nights == null;
      _nights = nights;
      _months = months;
    });
  }

  @override
  Widget build(BuildContext context) {
    final nights = _nights;
    final padding = EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context);
    return Scaffold(
      appBar: AppBar(title: const Text(olderNights)),
      body: switch (nights) {
        null || [] => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + padding,
          children: [
            if (_failed) LoadFailed(onRetry: _load),
            if (nights != null) const SoftNote(noOlderNights),
          ],
        ),
        _ => ListView.builder(
          padding: padding,
          itemCount: nights.length,
          itemBuilder: (context, i) {
            final n = nights[i];
            final month = monthOf(n.day);
            final row = NightRow(n, key: ValueKey(n.day), onTap: () => widget.onNight(n));
            if (i > 0 && monthOf(nights[i - 1].day) == month) return row;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [_MonthHead(month, _months[month]!), row],
            );
          },
        ),
      },
    );
  }
}

class _MonthHead extends StatelessWidget {
  const _MonthHead(this.month, this.slept);

  final String month;
  final List<SleptDay> slept;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 6),
    child: Semantics(
      container: true,
      header: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(monthLabel(month), style: cardTitle(context)),
          const SizedBox(height: 2),
          Text(
            monthLine(slept),
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ],
      ),
    ),
  );
}
