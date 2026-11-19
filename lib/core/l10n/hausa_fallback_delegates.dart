import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

/// Hausa fallbacks for the FRAMEWORK's own strings.
///
/// flutter_localizations does not ship `ha` translations for Material /
/// Cupertino widget chrome (tooltips, date-picker labels, semantics).
/// Without these delegates the app CRASHES when the locale is Hausa
/// (`No MaterialLocalizations found`). Our own UI strings come from the
/// app's ARB files and are fully Hausa; only framework-internal strings
/// fall back to English here — consistent with M-SYS-040's per-label
/// fallback rule.
class HausaMaterialLocalizationsDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const HausaMaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'ha';

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      GlobalMaterialLocalizations.delegate.load(const Locale('en'));

  @override
  bool shouldReload(HausaMaterialLocalizationsDelegate old) => false;
}

class HausaCupertinoLocalizationsDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const HausaCupertinoLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'ha';

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      GlobalCupertinoLocalizations.delegate.load(const Locale('en'));

  @override
  bool shouldReload(HausaCupertinoLocalizationsDelegate old) => false;
}
