import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/db.dart';
import '../../theme.dart';
import 'poison.dart';

const seelsorge = '0800 111 0 111';

// Ziffern und ein führendes Plus; „(0)“ fällt nach jeder Ländervorwahl weg, eine schlichte 0 nur nach der deutschen
String dialable(String typed) {
  final abroad = RegExp(r'^\D*(\+|00)').hasMatch(typed);
  final number = abroad ? typed.replaceFirst(RegExp(r'\(\s*0\s*\)'), '') : typed;
  final digits = number.replaceAll(RegExp(r'\D'), '');
  final plus = digits.isNotEmpty && RegExp(r'^\D*\+').hasMatch(number) ? '+' : '';
  return '$plus$digits'.replaceFirstMapped(RegExp(r'^(\+|00)490'), (m) => '${m[1]}49');
}

Future<void> dial(BuildContext context, String number) async {
  try {
    if (await launchUrl(Uri(scheme: 'tel', path: dialable(number)))) return;
  } catch (_) {
    // ohne Telefon-App wirft das Plugin, die Nummer muss trotzdem dastehen
  }
  if (!context.mounted) return;
  // eine Snackbar läge unter den Sheets, aus denen auch angerufen wird
  await showDialog<void>(
    context: context,
    animationStyle: modalMotion(context),
    builder: (dialog) => AlertDialog(
      title: const Text('Anrufen klappt gerade nicht.'),
      content: Text('Die Nummer ist $number.', style: Theme.of(dialog).textTheme.bodyLarge),
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.pop(dialog),
          icon: Icon(Icons.close_rounded, size: iconSize(dialog)),
          label: const Text('Schließen'),
        ),
      ],
    ),
  );
}

Future<void> openHotlines(BuildContext context, {AppDb? db}) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HotlinesPage(db: db)));

// Sperre und Fehlerseiten haben keine db, die Nummern stehen trotzdem da
class HotlinesPage extends StatefulWidget {
  const HotlinesPage({super.key, this.lead, this.onContinue, this.db, this.onPlan});

  // beides nur aus einem Fragebogen
  final String? lead;
  final VoidCallback? onContinue;
  final AppDb? db;
  // nur an der Sperre; antwortet mit dem Satz, warum es nicht ging
  final Future<String?> Function()? onPlan;

  @override
  State<HotlinesPage> createState() => _HotlinesPageState();
}

class _HotlinesPageState extends State<HotlinesPage> {
  var _busy = false;
  String? _why;

  Future<void> _plan() async {
    setState(() {
      _busy = true;
      _why = null;
    });
    final why = await widget.onPlan!();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _why = why;
    });
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final wide = OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52));
    final foot = [
      if (_why case final why?) ...[
        Semantics(liveRegion: true, child: Text(why, style: type.bodyLarge)),
        const SizedBox(height: 8),
      ],
      if (widget.onPlan != null)
        OutlinedButton.icon(
          onPressed: _busy ? null : _plan,
          style: wide,
          icon: Icon(Icons.lock_open_rounded, size: iconSize(context)),
          label: const Text('Entsperren und Plan öffnen', textAlign: TextAlign.center),
        ),
      if (widget.onContinue != null)
        OutlinedButton(
          onPressed: widget.onContinue,
          style: wide,
          child: const Text('Weiter zum Fragebogen', textAlign: TextAlign.center),
        ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('Hilfe')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          if (widget.lead case final lead?) ...[Text(lead, style: type.bodyLarge), const SizedBox(height: 20)],
          Hotlines(db: widget.db),
        ],
      ),
      bottomNavigationBar: foot.isEmpty
          ? null
          : SafeArea(
              minimum: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0) + sideInset(context),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: foot,
                ),
              ),
            ),
    );
  }
}

class Hotlines extends StatelessWidget {
  const Hotlines({super.key, this.db});

  final AppDb? db;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Wenn es gerade zu viel ist, musst du da nicht allein durch.', style: type.titleMedium),
        const SizedBox(height: 8),
        Text(
          'Die Telefonseelsorge ist kostenlos und rund um die Uhr erreichbar, auch anonym.',
          style: type.bodyLarge!.copyWith(color: p.inkSoft),
        ),
        const SizedBox(height: 16),
        const CallCard(name: 'Telefonseelsorge', number: seelsorge),
        const CallCard(name: 'Telefonseelsorge', number: '0800 111 0 222'),
        const CallCard(name: 'Notruf', number: '112', note: 'Bei akuter Gefahr für dich oder andere'),
        PoisonCard(db),
      ],
    );
  }
}

class CallCard extends StatelessWidget {
  const CallCard({super.key, required this.name, required this.number, this.note});

  final String name;
  final String number;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: p.inkSoft);

    return Semantics(
      container: true,
      button: true,
      excludeSemantics: true,
      label: ['$name anrufen', number, ?note].join(', '),
      onTap: () => dial(context, number),
      child: HelpCard(
        onTap: () => dial(context, number),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(name, style: soft),
                  Text(number, style: type.titleLarge),
                  if (note != null) Text(note!, style: soft),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(color: p.pill, shape: BoxShape.circle),
              child: Icon(Icons.call_rounded, color: p.onPill, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

class HelpCard extends StatelessWidget {
  const HelpCard({super.key, required this.child, this.onTap, this.minHeight = 72});

  final Widget child;
  final VoidCallback? onTap;
  final double minHeight;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: Palette.of(context).chip,
      shape: const RoundedRectangleBorder(borderRadius: cardRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            child: Align(alignment: Alignment.centerLeft, heightFactor: 1, child: child),
          ),
        ),
      ),
    ),
  );
}
