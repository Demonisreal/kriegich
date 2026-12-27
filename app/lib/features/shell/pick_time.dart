import 'package:material_ui/material_ui.dart';

Future<TimeOfDay?> pickTime(BuildContext context, {required TimeOfDay from, String? help}) {
  _dropKeyboard();
  return showTimePicker(context: context, initialTime: from, helpText: help);
}

Future<DateTime?> pickDate(
  BuildContext context, {
  required DateTime from,
  required DateTime first,
  required DateTime last,
  DateTime? today,
  required String help,
}) {
  _dropKeyboard();
  return showDatePicker(
    context: context,
    initialDate: from,
    firstDate: first,
    lastDate: last,
    currentDate: today,
    helpText: help,
  );
}

// sonst holt das Feld darunter die Tastatur nach dem Wählen zurück
void _dropKeyboard() => FocusManager.instance.primaryFocus?.unfocus();
