import 'package:intl/intl.dart';

import '../../l10n/gen/app_localizations.dart';

/// Long dates in a language `intl` has never heard of.
///
/// **The bug this exists for.** `intl` 0.20 ships date symbols for no `ha`
/// locale — its only `ha*` entry is `haw`, Hawaiian — and `DateFormat` does
/// not fall back for an unknown tag, it throws
/// `ArgumentError: Invalid locale "ha"`. So every screen that showed a date
/// with the app in Hausa threw during build: community detail, the wizard's
/// review step, and every `date` field in every tool. Nothing caught it,
/// because nothing had rendered a date in Hausa until the Phase 6 checkpoint
/// did it on purpose (BUILD_PLAN 6.6).
///
/// **The fix.** Hausa dates are composed here from the app's own month names,
/// which live in the ARB like every other string and therefore reach a native
/// reviewer through the same packet (`tool/l10n/review_packet.py`). English
/// keeps `intl`, which knows it properly.
///
/// Everything that formats a user-visible date goes through here. A bare
/// `DateFormat(locale)` anywhere in the app is a crash waiting for the next
/// language.
abstract final class AppDates {
  /// "28 July 2026" / "28 Yuli 2026".
  static String long(
    DateTime value,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    final local = value.toLocal();
    if (!hausa) return DateFormat.yMMMMd('en').format(local);
    return '${local.day} ${_monthHa(local.month, l10n)} ${local.year}';
  }

  /// "July 2026" / "Yuli 2026" — a month with no day (MOB-18's timeline).
  ///
  /// Same reasoning as [long], and the same reason it belongs here: a
  /// `DateFormat.yMMMM(locale)` at a call site would be the next Hausa crash.
  static String monthYear(
    DateTime value,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    final local = value.toLocal();
    if (!hausa) return DateFormat.yMMMM('en').format(local);
    return '${_monthHa(local.month, l10n)} ${local.year}';
  }

  /// "September" / "Satumba" — the month alone, for a picker whose year is elsewhere.
  static String monthName(int month, AppLocalizations l10n, {required bool hausa}) {
    if (hausa) return _monthHa(month, l10n);
    return DateFormat.MMMM('en').format(DateTime(2000, month));
  }

  /// `YYYY-MM` → the first of that month, or null for anything else.
  ///
  /// Deliberately strict. The capture and the plan grid both store a month as
  /// `YYYY-MM`, and quietly accepting a full date here would let a day reach a
  /// column that has never held one.
  static DateTime? parseMonth(String? value) {
    if (value == null || value.length != 7 || value[4] != '-') return null;
    final year = int.tryParse(value.substring(0, 4));
    final month = int.tryParse(value.substring(5, 7));
    if (year == null || month == null || month < 1 || month > 12) return null;
    return DateTime(year, month);
  }

  /// A date → `YYYY-MM`, the only shape those columns hold.
  static String formatMonth(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}';

  /// `YYYY-MM-DD` → that day at local midnight, or null for anything else.
  ///
  /// As strict as [parseMonth], for the mirror reason: a `date_range` stores
  /// full dates, and quietly accepting a month here would let a range half arrive
  /// with no day.
  static DateTime? parseIsoDate(String? value) {
    if (value == null || value.length != 10 || value[4] != '-' || value[7] != '-') {
      return null;
    }
    final year = int.tryParse(value.substring(0, 4));
    final month = int.tryParse(value.substring(5, 7));
    final day = int.tryParse(value.substring(8, 10));
    if (year == null || month == null || day == null) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final parsed = DateTime(year, month, day);
    // Reject 2026-02-31 rather than letting DateTime roll it into March.
    if (parsed.month != month || parsed.day != day) return null;
    return parsed;
  }

  /// A date → `YYYY-MM-DD`, the shape every `date` and `date_range` half stores.
  static String formatIsoDate(DateTime value) =>
      '${formatMonth(value)}-${value.day.toString().padLeft(2, '0')}';

  /// The Monday of the ISO week that holds [value], at local midnight.
  static DateTime isoWeekStart(DateTime value) {
    final day = DateTime(value.year, value.month, value.day);
    return day.subtract(Duration(days: day.weekday - DateTime.monday));
  }

  /// `(year, week)` per ISO 8601 — the week belongs to the year its Thursday is in,
  /// which is why 2027-01-01 is week 53 of 2026.
  static ({int year, int week}) isoWeek(DateTime value) {
    final day = DateTime(value.year, value.month, value.day);
    final thursday = day.add(Duration(days: DateTime.thursday - day.weekday));
    final ordinal = thursday.difference(DateTime(thursday.year)).inDays + 1;
    return (year: thursday.year, week: (ordinal - 1) ~/ 7 + 1);
  }

  /// "2026-W35" — the ISO label, for logs and tests. Never shown to a worker on
  /// its own; [weekLabel] is the readable form.
  static String formatIsoWeek(DateTime value) {
    final week = isoWeek(value);
    return '${week.year}-W${week.week.toString().padLeft(2, '0')}';
  }

  /// "Week 35 · 24–30 August 2026" / "Mako 35 · 24–30 Agusta 2026".
  ///
  /// Composed from [monthName] rather than a `DateFormat` range, for the reason the
  /// whole module exists. A week that crosses a month or a year names both ends
  /// in full ("29 December 2025 – 4 January 2026").
  static String weekLabel(
    DateTime monday,
    AppLocalizations l10n, {
    required bool hausa,
  }) {
    final start = isoWeekStart(monday);
    final end = start.add(const Duration(days: 6));
    final String range;
    if (start.month == end.month) {
      range =
          '${start.day}–${end.day} ${monthName(start.month, l10n, hausa: hausa)} ${start.year}';
    } else if (start.year == end.year) {
      range =
          '${start.day} ${monthName(start.month, l10n, hausa: hausa)} – ${end.day} ${monthName(end.month, l10n, hausa: hausa)} ${start.year}';
    } else {
      range =
          '${start.day} ${monthName(start.month, l10n, hausa: hausa)} ${start.year} – ${end.day} ${monthName(end.month, l10n, hausa: hausa)} ${end.year}';
    }
    return l10n.weekLabel(isoWeek(start).week, range);
  }

  /// True when `intl` can format dates for this locale at all. Only `en` is
  /// initialized in this app, and Hausa is handled above.
  static bool intlKnows(String languageCode) => languageCode == 'en';

  static String _monthHa(int month, AppLocalizations l10n) => switch (month) {
        1 => l10n.monthJanuary,
        2 => l10n.monthFebruary,
        3 => l10n.monthMarch,
        4 => l10n.monthApril,
        5 => l10n.monthMay,
        6 => l10n.monthJune,
        7 => l10n.monthJuly,
        8 => l10n.monthAugust,
        9 => l10n.monthSeptember,
        10 => l10n.monthOctober,
        11 => l10n.monthNovember,
        _ => l10n.monthDecember,
      };
}
