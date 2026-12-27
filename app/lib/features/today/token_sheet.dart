import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../src/rust/api/motivation.dart';
import '../../theme.dart';
import 'player.dart';
import 'today.dart';
import 'track.dart';

enum _Ask { today, tomorrow }

Future<String?> showTokenSheet(
  BuildContext context,
  ValueListenable<Today?> today,
  TokenActions Function(String day) actions, {
  bool askToday = false,
}) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => TokenSheet(today: today, actions: actions, askToday: askToday),
);

class TokenSheet extends StatefulWidget {
  const TokenSheet({super.key, required this.today, required this.actions, this.askToday = false});

  final ValueListenable<Today?> today;
  final TokenActions Function(String day) actions;
  // von der Hilfe-Seite: nur die Frage zu heute, danach geht das Sheet zu
  final bool askToday;

  @override
  State<TokenSheet> createState() => _TokenSheetState();
}

class _TokenSheetState extends State<TokenSheet> {
  late _Ask? _ask = widget.askToday ? _Ask.today : null;
  bool _busy = false;
  bool _failed = false;

  Future<void> _run(Future<void> Function() action, [String? done]) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await action();
      _settle(done);
    } catch (e) {
      logCause('Token nicht eingesetzt', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  void _settle(String? done) {
    if (!mounted) return;
    if (widget.askToday) {
      closeRoute(context, done);
    } else {
      setState(() {
        _busy = _failed = false;
        _ask = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: widget.today,
      builder: (context, t, _) {
        final s = t?.standing;
        if (t == null || s == null) return const SizedBox(height: 48);
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                switch (_ask) {
                  null => _overview(t, s),
                  _Ask.today => _askToday(t, s),
                  _Ask.tomorrow => _askTomorrow(t, s),
                },
                if (_failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(notSaved, style: Theme.of(context).textTheme.bodyLarge),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _overview(Today t, Standing s) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: p.inkSoft);
    final act = widget.actions(t.day);
    // Tage, die heute schließen, kann auch das nächste Token nicht mehr retten
    final later = s.rescuable.where((r) => r.until != t.day).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // liveRegion: TalkBack sagt den Rücksprung aus einer Frage an
        Semantics(header: true, liveRegion: true, child: Text('Tokens', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text('${s.tokens} im Vorrat', style: soft),
        const SizedBox(height: 8),
        ExcludeSemantics(
          child: Row(
            children: [
              for (var i = 0; i < s.stockMax; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                i < s.tokens
                    ? const Cover(apricot, size: 24)
                    : Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          border: Border.all(color: p.ring, width: 1.5),
                          borderRadius: const BorderRadius.all(Radius.circular(6)),
                        ),
                      ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        Text(switch (s.nextToken) {
          NextToken.points => '${s.points} von ${s.pointsPerToken} Punkten bis zum nächsten Token.',
          NextToken.tomorrow => 'Das nächste Token kommt morgen früh.',
          NextToken.stockFull => 'Vorrat voll. Deine Punkte warten, bis wieder Platz ist.',
        }, style: type.titleMedium),
        const SizedBox(height: 8),
        Segments(filled: [for (var i = 0; i < s.pointsPerToken; i++) i < s.points], on: p.ink, off: p.line, height: 6),
        const SizedBox(height: 8),
        Text('Jede erledigte Aufgabe bringt 1 Punkt, mit Nachweis 2. Höchstens ein Token pro Tag.', style: soft),
        if (s.rescuable.isNotEmpty) ...[
          const Heading('Verpasste Tage', padding: EdgeInsets.only(top: 28, bottom: 8)),
          for (final r in s.rescuable)
            _DayRow(
              day: r.day,
              until: r.until == t.day ? 'noch heute rettbar' : 'bis ${weekdayOf(r.until)}',
              onRescue: s.tokens > 0 && !_busy ? () => _run(() => act.rescue(r.day)) : null,
            ),
          if (s.tokens == 0 && later > 0)
            Text(
              later == 1
                  ? 'Mit dem nächsten Token kannst du ihn retten.'
                  : 'Mit den nächsten Tokens kannst du sie retten.',
              style: soft,
            ),
        ],
        const Heading('Ruhetag', padding: EdgeInsets.only(top: 28, bottom: 8)),
        if (quietLine(s, reminders: t.prefs.remindersOn) case final line?)
          Text(line, style: type.bodyLarge)
        else
          _Choice(
            text: 'Heute geht nichts',
            price: s.tokens > 0
                ? 'kostet 1 Token'
                : s.pauseFree
                ? 'nutzt die freie Pause dieser Woche'
                : 'weder Token noch Pause übrig',
            onPressed: () => setState(() => _ask = _Ask.today),
          ),
        const SizedBox(height: 8),
        if (t.tomorrowOff)
          Row(
            children: [
              Expanded(child: Text('Morgen ist frei.', style: type.bodyLarge)),
              OutlinedButton(onPressed: act.cancelTomorrow, child: const Text('Zurücknehmen')),
            ],
          )
        else
          _Choice(
            text: 'Morgen frei',
            price: s.tokens > 0
                ? 'kostet morgen früh 1 Token'
                : s.pauseFreeTomorrow
                ? 'ohne Token nimmt Kriegich die freie Pause'
                : 'kein Token da, die freie Pause dieser Woche ist verbraucht',
            onPressed: () => setState(() => _ask = _Ask.tomorrow),
          ),
        const SizedBox(height: 20),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: t.autoOn,
          onChanged: act.setAuto,
          title: Text('Automatisch einsetzen', style: type.titleMedium),
          subtitle: Text(
            'Rettet verpasste Tage über Nacht, wenn der Vorrat für alle reicht. Gilt ab heute.',
            style: soft,
          ),
        ),
      ],
    );
  }

  Widget _askToday(Today t, Standing s) {
    if (s.restToday) {
      return _Question(
        title: 'Heute geht nichts',
        text: s.today == DayStatus.pause
            ? 'Heute ist schon Pause. Dein Streak bleibt stehen, wo er ist.'
            : 'Heute ist schon Ruhetag. Dein Streak hält.',
        confirm: 'Verstanden',
        onConfirm: () => _settle(null),
      );
    }
    if (s.tokens > 0) {
      return _Question(
        title: 'Heute geht nichts',
        text:
            'Dann ist heute Ruhetag. Das kostet ein Token, dein Streak hält. '
            'Schaffst du heute doch etwas, bekommst du das Token zurück.',
        confirm: 'Ruhetag nehmen',
        onConfirm: _busy ? null : () => _run(widget.actions(t.day).restToday, 'Heute ist Ruhetag.'),
        onCancel: () => _settle(null),
      );
    }
    if (s.pauseFree) {
      return _Question(
        title: 'Heute geht nichts',
        text:
            'Dann machst du heute Pause. Dein Streak bleibt stehen, wo er ist. '
            'Die freie Pause gibt es einmal pro Woche.',
        confirm: 'Pause machen',
        onConfirm: _busy ? null : () => _run(widget.actions(t.day).pauseToday, 'Heute ist Pause.'),
        onCancel: () => _settle(null),
      );
    }
    const honest =
        'Das ist in Ordnung. Ohne Token und ohne freie Pause kann dein Streak heute brechen. '
        'GESAMT bleibt: Was du geschafft hast, geht nicht verloren.';
    // mit Erinnerungen aus gibt es nichts abzuschalten
    if (!t.prefs.remindersOn) {
      return _Question(title: 'Heute geht nichts', text: honest, confirm: 'Verstanden', onConfirm: () => _settle(null));
    }
    if (s.quietToday) {
      return _Question(
        title: 'Heute geht nichts',
        text: 'Für heute kommen keine Erinnerungen an Aufgaben mehr.',
        confirm: 'Verstanden',
        onConfirm: () => _settle(null),
      );
    }
    return _Question(
      title: 'Heute geht nichts',
      text: '$honest Erinnerungen an Aufgaben kommen heute keine mehr.',
      confirm: 'Erinnerungen für heute aus',
      onConfirm: _busy
          ? null
          : () => _run(widget.actions(t.day).quietToday, 'Für heute kommen keine Erinnerungen an Aufgaben mehr.'),
      onCancel: () => _settle(null),
    );
  }

  Widget _askTomorrow(Today t, Standing s) => _Question(
    title: 'Morgen frei',
    text:
        'Morgen ist dein Ruhetag. Abgerechnet wird erst morgen früh: mit einem Token, '
        'sonst mit der freien Pause der Woche. Reicht beides nicht, zählt der Tag ganz normal.',
    confirm: 'Morgen frei nehmen',
    onConfirm: _busy ? null : () => _run(widget.actions(t.day).restTomorrow, 'Morgen ist frei.'),
    onCancel: () => _settle(null),
  );
}

class _Question extends StatelessWidget {
  const _Question({
    required this.title,
    required this.text,
    required this.confirm,
    required this.onConfirm,
    this.onCancel,
  });

  final String title;
  final String text;
  final String confirm;
  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, liveRegion: true, child: Text(title, style: type.headlineSmall)),
        const SizedBox(height: 12),
        Text(text, style: type.bodyLarge),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: onConfirm,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          child: Text(confirm),
        ),
        if (onCancel != null) ...[
          const SizedBox(height: 8),
          TextButton(onPressed: onCancel, child: const Text('Abbrechen')),
        ],
      ],
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({required this.text, required this.price, required this.onPressed});

  final String text;
  final String price;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton(onPressed: onPressed, child: Text(text)),
        const SizedBox(height: 4),
        Text(
          price,
          textAlign: TextAlign.center,
          style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
    );
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow({required this.day, required this.until, required this.onRescue});

  final String day;
  final String until;
  final VoidCallback? onRescue;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(color: p.chip, borderRadius: cardRadius),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(dateLabel(day), style: Theme.of(context).textTheme.titleMedium),
                Text(until, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft)),
              ],
            ),
          ),
          if (onRescue != null) FilledButton(onPressed: onRescue, child: const Text('Retten')),
        ],
      ),
    );
  }
}
