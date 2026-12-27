import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../theme.dart';
import '../shell/editor_page.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import 'day_sheet.dart';
import 'fields.dart';
import 'health.dart';

const _spans = [6, 12, 24, 36, 120];

class CheckupEditor extends StatefulWidget {
  const CheckupEditor({super.key, required this.db, this.checkup});

  final AppDb db;
  // null heißt neu
  final Checkup? checkup;

  @override
  State<CheckupEditor> createState() => _CheckupEditorState();
}

class _CheckupEditorState extends State<CheckupEditor> with HealthSaving {
  Checkup? _checkup;
  final _title = TextEditingController();
  final _titleFocus = FocusNode();
  CheckupKind? _kind;
  String? _last;
  int? _months;
  String? _next;
  // selbst eingestellte Monate überschreibt eine andere Vorlage nicht
  bool _ownMonths = false;
  bool _future = false;
  bool _found = false;
  bool _tried = false;
  // der Name, den es als Vorlage schon gibt
  String? _taken;
  late String _start;

  @override
  void initState() {
    super.initState();
    _fill(widget.checkup);
    _title.addListener(() => setState(_match));
  }

  @override
  void dispose() {
    _title.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  void _fill(Checkup? checkup) {
    _checkup = checkup;
    _last = checkup?.lastDay;
    _months = checkup?.months;
    _next = checkup?.nextDay;
    _ownMonths = checkup != null;
    _future = false;
    _title.text = checkup?.title ?? '';
    _start = _shape();
  }

  String _shape() => [_title.text.trim(), _last, _months, _next].join('\u0000');

  void _match() {
    final kind = kindNamed(_title.text);
    if (kind == _kind) return;
    _kind = kind;
    if (!_ownMonths) _months = kind?.months;
  }

  // die Vorlage gibt es schon: ihren Eintrag öffnen, kein zweiter
  Future<bool> _openExisting() async {
    final kind = kindNamed(_title.text);
    if (_checkup != null || kind == null) return false;
    final there = await widget.db.checkupLike(kind.key);
    if (there == null || !mounted) return false;
    setState(() {
      // was hier schon gewählt ist, gilt vor dem alten Stand
      final (last, months, own, next) = (_last, _months, _ownMonths, _next);
      _fill(there);
      if (own) _months = months;
      _next = next ?? _next;
      if (last != null) _was(last);
      _found = true;
    });
    return true;
  }

  Future<void> _picked() async {
    try {
      await _openExisting();
    } catch (e) {
      // beim Speichern wird noch einmal nachgesehen
      logCause('Vorsorge nicht geladen', e);
    }
  }

  Future<void> _pick({required bool last}) async {
    final String today;
    try {
      today = await widget.db.today();
    } catch (e) {
      logCause('Tag nicht gelesen', e);
      if (mounted) snack(context, notSaved);
      return;
    }
    if (!mounted) return;
    final day = await pickDay(
      context,
      day: (last ? _last : _next) ?? today,
      today: today,
      help: last ? 'Wann warst du zuletzt?' : 'Nächstes Datum',
    );
    if (day == null || !mounted) return;
    setState(() {
      if (!last) {
        _next = day;
      } else if (!(_future = day.compareTo(today) > 0)) {
        _was(day);
      }
    });
  }

  // ein festes Datum bis dahin ist damit erledigt, wie bei „War dort“
  void _was(String day) {
    _last = day;
    if (_next case final next? when day.compareTo(next) >= 0) _next = null;
  }

  void _setMonths(int? months) => setState(() {
    _ownMonths = true;
    _months = months;
  });

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _tried = true);
      return _titleFocus.requestFocus();
    }
    await finish(() async {
      if (await _openExisting()) return null;
      final old = _checkup;
      final kind = _kind;
      if (old != null && old.preset == null && kind != null && await widget.db.checkupLike(kind.key) != null) {
        if (mounted) setState(() => _taken = _title.text);
        return null;
      }
      // die Ruhe galt für das alte Datum
      final moved = old != null && (old.lastDay, old.months, old.nextDay) != (_last, _months, _next);
      final fields = CheckupsCompanion(
        title: Value(title),
        preset: Value(old?.preset ?? kind?.key),
        lastDay: Value(_last),
        months: Value(_months),
        nextDay: Value(_next),
        quietUntil: moved ? const Value(null) : const Value.absent(),
      );
      return switch (old) {
        null => (text: 'Eingetragen: $title', undo: await widget.db.addCheckup(fields)),
        final c => (text: 'Geändert: $title', undo: await widget.db.changeCheckup(c.id, fields)),
      };
    });
  }

  Future<void> _remove() =>
      finish(() async => (text: 'Gelöscht: ${_checkup!.title}', undo: await widget.db.dropCheckup(_checkup!.id)));

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    // Vorlagen behalten ihren Namen, sonst passte der Satz auf „Heute“ nicht mehr
    final named = _checkup?.preset != null;
    Widget day(String? day, String empty, {required bool last}) => OutlinedButton.icon(
      onPressed: () => _pick(last: last),
      icon: Icon(Icons.event_rounded, size: icon),
      label: Text(
        day == null ? empty : fullDate(day),
        semanticsLabel: '${last ? 'Zuletzt' : 'Nächstes Datum'}: ${day == null ? 'Tag wählen' : fullDate(day)}',
      ),
    );
    return EditorPage(
      title: _checkup == null
          ? 'Neue Vorsorge'
          : named
          ? _checkup!.title
          : 'Vorsorge bearbeiten',
      changed: _shape() != _start,
      missing: _tried && _title.text.trim().isEmpty
          ? 'Schreib noch dazu, worum es geht.'
          : _taken == _title.text
          ? '${_kind?.name} gibt es schon. Nimm einen anderen Namen.'
          : null,
      onSave: busy ? null : _save,
      children: [
        if (_found)
          Semantics(liveRegion: true, child: const SoftNote('Den Eintrag gibt es schon. Hier kannst du ihn ändern.')),
        if (!named)
          SectionCard(
            heading: 'Worum geht es?',
            children: [
              if (_checkup == null)
                FillChips(names: [for (final k in checkupKinds) k.name], text: _title, onPicked: _picked),
              HealthField(label: 'Name', captioned: false, text: _title, focus: _titleFocus, hint: 'Etwas anderes'),
            ],
          ),
        SectionCard(
          heading: 'Wann warst du zuletzt?',
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                day(_last, 'Tag wählen', last: true),
                PickChip(
                  'Weiß ich nicht',
                  selected: _last == null,
                  onSelected: (_) => setState(() {
                    _last = null;
                    _future = false;
                  }),
                ),
              ],
            ),
            if (_future) Semantics(liveRegion: true, child: Text(futureDay, style: type.bodyLarge)),
          ],
        ),
        SectionCard(
          heading: 'Wann wieder?',
          children: [
            Text('Der Abstand ist nur ein Vorschlag. Was für dich gilt, sagt dir deine Praxis.', style: soft),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final span in _spans)
                  PickChip(
                    _capital(everyText(span)),
                    selected: _months == span,
                    onSelected: (on) => _setMonths(on ? span : null),
                  ),
              ],
            ),
            ClearableStepper(
              label: 'Abstand',
              count: _months,
              min: 1,
              max: 120,
              start: 12,
              text: everyText,
              lessTip: 'Öfter',
              moreTip: 'Seltener',
              onChanged: _setMonths,
            ),
            const SizedBox(height: 4),
            Text('Oder ein festes Datum, zum Beispiel aus dem Impfpass. Es geht dem Abstand vor.', style: soft),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                day(_next, 'Nächstes Datum', last: false),
                if (_next != null)
                  TextButton.icon(
                    onPressed: () => setState(() => _next = null),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Leeren', semanticsLabel: 'Nächstes Datum leeren'),
                  ),
              ],
            ),
          ],
        ),
        if (_checkup != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : _remove,
              icon: Icon(Icons.delete_outline_rounded, size: icon),
              label: const Text('Vorsorge löschen'),
            ),
          ),
      ],
    );
  }
}

String _capital(String text) => text[0].toUpperCase() + text.substring(1);
