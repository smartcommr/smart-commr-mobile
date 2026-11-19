import 'package:flutter/material.dart';

/// Contract pictogram keys → glyphs (rendering contract §2: `pictogram` is a
/// key into the shared registry, and the assets ship with the app).
///
/// Every published document's keys are covered; an unknown key from a future
/// document falls back to a neutral marker rather than a blank space, because
/// a section without a pictogram is a section low-literacy users cannot scan
/// (M-SYS-041). Illustrated assets replace these glyphs behind the same keys.
const _glyphs = <String, IconData>{
  'app': Icons.smartphone_rounded,
  'building': Icons.apartment_rounded,
  'calendar': Icons.calendar_month_rounded,
  'certificate': Icons.workspace_premium_rounded,
  'checklist': Icons.checklist_rounded,
  'clipboard': Icons.assignment_rounded,
  'clock': Icons.schedule_rounded,
  'computer': Icons.computer_rounded,
  'group': Icons.groups_rounded,
  'health': Icons.local_hospital_rounded,
  'leader': Icons.person_pin_rounded,
  'link': Icons.link_rounded,
  'map': Icons.map_rounded,
  'map_pin': Icons.place_rounded,
  'market': Icons.storefront_rounded,
  'needs': Icons.priority_high_rounded,
  'person': Icons.person_rounded,
  'problem': Icons.report_problem_rounded,
  'ranking': Icons.leaderboard_rounded,
  'resources': Icons.inventory_2_rounded,
  'road': Icons.add_road_rounded,
  'school': Icons.school_rounded,
  'shield': Icons.shield_rounded,
  'signature': Icons.draw_rounded,
  'skills': Icons.handyman_rounded,
  'speech': Icons.campaign_rounded,
  'stakeholder': Icons.handshake_rounded,
  'training': Icons.cast_for_education_rounded,
  'tree': Icons.park_rounded,
  'village': Icons.holiday_village_rounded,
  'water': Icons.water_drop_rounded,
};

IconData pictogramGlyph(String? key) =>
    _glyphs[key] ?? Icons.label_important_outline_rounded;

/// Option codes → glyphs, for the tile lists a low-literacy worker scans
/// rather than reads (M-MOB02-020: "one column, pictogram per option";
/// M-SYS-041).
///
/// Keyed on the refdata **code**, because that is the stable thing — the label
/// is translated and the sort order is editable, but `ms_excel` is `ms_excel`
/// in every language. Refdata carries no pictogram column of its own (raised
/// with the backend), so the mapping lives with the assets, exactly as the
/// contract's section pictograms do.
///
/// Returns null for an unknown code, and that is the whole design: a tile in a
/// list this build has no pictograms for renders as it always has, rather than
/// putting the same neutral glyph beside eleven different answers, which is
/// worse than none — it reads as "these are all the same kind of thing".
const _optionGlyphs = <String, IconData>{
  // MON-01 / MOB-08 activity status (`plan_activity_status`). Here rather than in a
  // switch inside the tracker's status chip, so a status an admin adds arrives with no
  // icon — as the registry intends — instead of borrowing the wrong one.
  'planned': Icons.event_note_rounded,
  'ongoing': Icons.play_circle_outline_rounded,
  'completed': Icons.check_circle_outline_rounded,
  // MOB-02 §C qualifications
  'ssce': Icons.school_rounded,
  'nce_ond': Icons.menu_book_rounded,
  'hnd_bsc': Icons.workspace_premium_rounded,
  'post_graduate': Icons.military_tech_rounded,
  // MOB-02 §D trainings
  'community_mobilization': Icons.groups_rounded,
  'm_and_e': Icons.query_stats_rounded,
  'stakeholder_engagement': Icons.handshake_rounded,
  'program_management': Icons.account_tree_rounded,
  'report_writing': Icons.edit_document,
  'strategic_planning': Icons.flag_rounded,
  // MOB-02 §E languages
  'hausa': Icons.record_voice_over_rounded,
  'igbo': Icons.record_voice_over_rounded,
  'yoruba': Icons.record_voice_over_rounded,
  'pidgin': Icons.record_voice_over_rounded,
  'fulfulde': Icons.record_voice_over_rounded,
  'english': Icons.record_voice_over_rounded,
  // MOB-02 §F core skills
  'information_technology': Icons.computer_rounded,
  'inter_personal_communication': Icons.forum_rounded,
  'decision_making': Icons.alt_route_rounded,
  'analytical_skills': Icons.insights_rounded,
  'problem_solving': Icons.extension_rounded,
  // MOB-02 §G IT skills
  'ms_word': Icons.description_rounded,
  'ms_excel': Icons.table_chart_rounded,
  'ms_powerpoint': Icons.slideshow_rounded,
  // MOB-02 §H data applications
  'kobo_collect': Icons.smartphone_rounded,
  'commcare': Icons.phonelink_setup_rounded,
  'survey_cto': Icons.assignment_turned_in_rounded,
  'odk': Icons.list_alt_rounded,
  'dhis': Icons.hub_rounded,
  // Shared across lists — "Others, specify" appears in six of them.
  'others': Icons.more_horiz_rounded,
};

IconData? optionGlyph(String code) => _optionGlyphs[code];
