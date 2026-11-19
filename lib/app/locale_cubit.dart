import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Language switch (M-SYS-040): English ⇄ Hausa, instant, persisted per
/// device. A null state follows the device locale (resolving to English
/// when the device language is unsupported).
class LocaleCubit extends Cubit<Locale?> {
  LocaleCubit(this._prefs) : super(_read(_prefs));

  static const _key = 'app_locale';
  final SharedPreferences _prefs;

  static Locale? _read(SharedPreferences prefs) {
    final code = prefs.getString(_key);
    return code == null ? null : Locale(code);
  }

  Future<void> setLocale(Locale locale) async {
    emit(locale);
    await _prefs.setString(_key, locale.languageCode);
  }
}
