import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/savings.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../money/item_editor.dart';
import '../money/money.dart';
import '../money/sheets.dart';
import 'savings.dart';

// das eigene Bild in voller Breite, höchstens halb so hoch wie der Bildschirm; nie ein Knopf
class WishPhoto extends StatelessWidget {
  const WishPhoto({super.key, required this.dir, required this.path, this.whole = false});

  final Directory? dir;
  final String path;
  final bool whole;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (:width, :height) = switch (MediaQuery.sizeOf(context)) {
      final size => (width: size.width, height: size.height),
    };
    final high = whole ? height / 2 : min(min(width, 600) * 0.62, height / 2);
    // auf einem anderen Handy fehlt die Datei
    final drawn = SizedBox(
      height: 96,
      child: Center(
        child: Symbol(Sym.jar, size: 56, ink: p.ink, spark: apricot),
      ),
    );
    if (dir == null) return drawn;
    return ExcludeSemantics(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: high),
        child: Image.file(
          File('${dir!.path}/$path'),
          width: double.infinity,
          height: whole ? null : high,
          fit: whole ? BoxFit.contain : BoxFit.cover,
          cacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).round(),
          errorBuilder: (_, _, _) => drawn,
        ),
      ),
    );
  }
}

// was zum Rechnen fehlt, einmal für alle Wünsche
class LackNote extends StatelessWidget {
  const LackNote({super.key, required this.lack, required this.db, required this.page, required this.now});

  final Lack lack;
  final AppDb db;
  final SavingsPage page;
  final DateTime Function() now;

  Future<void> _turnOn(BuildContext context) async {
    try {
      await db.savePrefs(const SettingsCompanion(moneyOn: Value(true)));
    } catch (e) {
      logCause('Geld nicht eingeschaltet', e);
      if (context.mounted) snack(context, notSaved);
    }
  }

  Future<void> _then(BuildContext context, Future<Done?> shown) async {
    final done = await shown;
    if (done != null && context.mounted) showDone(context, done);
  }

  @override
  Widget build(BuildContext context) {
    final action = switch (lack) {
      Lack.rule => null,
      Lack.money => ('Geld einschalten', Icons.toggle_on_rounded, () => _turnOn(context)),
      Lack.balance || Lack.oldBalance => (
        'Kontostand eintragen',
        Icons.edit_rounded,
        () => _then(context, showBalanceSheet(context, db, page: page.money, now: now())),
      ),
      Lack.income => (
        'Posten eintragen',
        Icons.add_rounded,
        () => _then(context, openMoneyItem(context, db, stand: page.money.stand, now: now())),
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(lackText[lack]!, style: Theme.of(context).textTheme.bodyLarge),
        if (action case (final word, final icon, final onPressed)) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: onPressed,
            icon: Icon(icon, size: iconSize(context)),
            label: Text(word),
          ),
        ],
      ],
    );
  }
}
