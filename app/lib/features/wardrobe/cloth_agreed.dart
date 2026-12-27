import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/wardrobe.dart';
import '../shell/ai_notice.dart';

const _sent = {
  ClothSend.photo: [
    'Das Foto geht verkleinert und ohne Ort und Zeit an deinen Server. Der fragt damit Claude, eine KI der Firma '
        'Anthropic. Sonst geht nichts mit.',
    'Dein Server hebt das Foto nicht auf. Anthropic löscht es nach eigenen Angaben nach spätestens 30 Tagen, in '
        'Ausnahmen später.',
    'Am besten ist nur die Sache oder das Etikett im Bild, kein Mensch.',
  ],
  ClothSend.outfits: [
    'Bis zu 40 Sachen gehen an deinen Server, jede mit Name, Art, Farbe und verkleinertem Foto ohne Ort und Zeit. Der '
        'fragt damit Claude, eine KI der Firma Anthropic.',
    'Dazu kommt, was für dich nicht zusammenpasst. Sonst nichts.',
    'Dein Server hebt nichts davon auf. Anthropic löscht es nach eigenen Angaben nach spätestens 30 Tagen, in '
        'Ausnahmen später.',
    'Am besten ist auf jedem Foto nur die Sache, kein Mensch.',
  ],
  ClothSend.check: [
    'Die Sachen aus diesem Outfit gehen an deinen Server, jede mit Name, Art, Farbe und verkleinertem Foto ohne Ort '
        'und Zeit. Der fragt damit Claude, eine KI der Firma Anthropic.',
    'Dazu kommt, was du bei „Wofür?“ gewählt hast, etwa „Büro“. Sonst nichts.',
    'Dein Server hebt nichts davon auf. Anthropic löscht es nach eigenen Angaben nach spätestens 30 Tagen, in '
        'Ausnahmen später.',
    'Am besten ist auf jedem Foto nur die Sache, kein Mensch.',
  ],
};

// false heißt: nichts verschicken
Future<bool> clothAgreed(BuildContext context, AppDb db, ClothSend what) async {
  if (await db.clothTold(what)) return context.mounted;
  if (!context.mounted || await showSent(context, _sent[what]!) == null) return false;
  await db.noteClothTold(what);
  return context.mounted;
}
