import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:material_ui/material_ui.dart';

const germanDelegates = <LocalizationsDelegate<dynamic>>[_GermanDelegate(), ...GlobalMaterialLocalizations.delegates];

class _GermanDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _GermanDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'de';

  @override
  Future<MaterialLocalizations> load(Locale locale) {
    // lädt nebenbei die Monatsnamen, die DateFormat gleich braucht
    GlobalMaterialLocalizations.delegate.load(locale);
    // ohne Warten, sonst bleibt das erste Bild des Weckers leer
    return SynchronousFuture(
      _German(
        fullYearFormat: DateFormat.y('de'),
        compactDateFormat: DateFormat.yMd('de'),
        shortDateFormat: DateFormat.yMMMd('de'),
        mediumDateFormat: DateFormat.MMMEd('de'),
        longDateFormat: DateFormat.yMMMMEEEEd('de'),
        yearMonthFormat: DateFormat.yMMMM('de'),
        shortMonthDayFormat: DateFormat.MMMd('de'),
        decimalFormat: NumberFormat.decimalPattern('de'),
        twoDigitZeroPaddedFormat: NumberFormat('00', 'de'),
      ),
    );
  }

  @override
  bool shouldReload(_GermanDelegate old) => false;
}

class _German extends MaterialLocalizationDe {
  const _German({
    required super.fullYearFormat,
    required super.compactDateFormat,
    required super.shortDateFormat,
    required super.mediumDateFormat,
    required super.longDateFormat,
    required super.yearMonthFormat,
    required super.shortMonthDayFormat,
    required super.decimalFormat,
    required super.twoDigitZeroPaddedFormat,
  });

  // Flutter übersetzt die Fläche hinter einem Blatt mit „Gitter“, TalkBack liest das vor
  @override
  String get scrimLabel => 'Hintergrund';
}
