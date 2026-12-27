import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../src/rust/api/purchases.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart' show Done;
import '../tasks/labels.dart' show daysFrom;

const homeHeading = 'Zuhause';
const homeEmpty = 'Noch nichts da. Was du auf der Einkaufsliste abhakst, steht danach hier.';
const lowHeading = 'Geht bald leer';
const lowOff = 'Aus heißt: Nichts kommt mehr von selbst auf die Einkaufsliste.';
const lowMeta = 'geht wohl bald leer';
const scanHeading = 'Kassenbons fotografieren';
const scanOff = 'Aus heißt: kein „Bon einlesen“ auf der Einkaufsliste. Gelesen wird über deinen Server von Claude.';
const receiptsHeading = 'Alte Bons';

const shops = ['Rewe', 'Edeka', 'Aldi', 'Lidl', 'dm', 'Rossmann'];

String packsText(int n) => n == 1 ? '1 Packung' : '$n Packungen';

String boughtText(String day, String today) => switch (daysFrom(day, today)) {
  <= 0 => 'heute gekauft',
  1 => 'gestern gekauft',
  final n when n < 14 => 'gekauft vor $n Tagen',
  final n when n < 60 => 'gekauft vor ${n ~/ 7} Wochen',
  final n => 'gekauft vor ${n ~/ 30} Monaten',
};

String supplyText(HomeSupply supply, {int days = 0}) => switch (supply.kind) {
  // genug Käufe, aber alle dicht beieinander
  OutlookKind.learning when days >= 4 => 'Das braucht noch ein paar Wochen.',
  OutlookKind.learning when supply.more == 1 => 'Noch ein Kauf, dann kann ich etwas dazu sagen.',
  OutlookKind.learning => 'Noch ${supply.more} Käufe, dann kann ich etwas dazu sagen.',
  OutlookKind.uneven => 'Das schwankt zu stark, um etwas zu sagen.',
  OutlookKind.lasts => 'Eine Packung hält meist ${_about(supply.days!)}.',
};

String _about(int days) => switch (days) {
  1 => 'etwa einen Tag',
  < 14 => 'etwa $days Tage',
  < 60 => 'etwa ${(days / 7).round()} Wochen',
  _ => 'etwa ${(days / 30).round()} Monate',
};

String draftsText(int n) => n == 1 ? '1 Bon zum Prüfen' : '$n Bons zum Prüfen';

String shopName(String shop) => shop.isEmpty ? 'Kassenbon' : shop;

// „REWE, 34,17 €“
String receiptText(String shop, int cents) => '${shopName(shop)}, ${euros(cents)}';

const tinned = ' aus der Dose';

// was vor dem Namen steht, „2 “ oder „4 Stück “
String countOf(String line, String name) {
  final tidy = line.trim().replaceAll(RegExp(r'\s+'), ' ');
  // „2 Dosen Mais“ liest Rust als „Mais aus der Dose“
  final typed = tidy.endsWith(name) ? name : name.replaceFirst(tinned, '');
  return tidy.substring(0, tidy.length - typed.length);
}

bool bareCount(String count) => count.isNotEmpty && !RegExp(r'\p{L}\.?\s*$', unicode: true).hasMatch(count);

// Stand für die Zeile unter „Essen“
String homeCount(int n) => switch (n) {
  0 => 'Noch nichts da',
  1 => '1 Sache',
  _ => '$n Sachen',
};

void showUndo(BuildContext context, Done done) {
  // die Seite darunter kann schon zu sein
  final app = Navigator.of(context).context;
  snack(
    app,
    done.text,
    undo: () async {
      try {
        await done.undo();
      } catch (e) {
        logCause('Einkauf nicht zurückgenommen', e);
        if (app.mounted) showUndo(app, (text: notSaved, undo: done.undo));
      }
    },
  );
}
