import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/app_dates.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/big_segmented.dart';
import '../../../core/widgets/choice_tile.dart';
import '../../../core/widgets/counter_stepper.dart';
import '../../../core/widgets/fields/app_date_field.dart';
import '../../../core/widgets/fields/app_month_field.dart';
import '../../../core/widgets/fields/app_text_input.dart';
import '../../../core/widgets/fields/app_week_field.dart';
import '../../../core/widgets/fields/geo_picker_field.dart';
import '../../../core/widgets/fields/input_formatters.dart';
import '../../../core/widgets/fields/picker_row.dart';
import '../../../core/widgets/suggestion_chips.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../data/option_catalog.dart';
import '../domain/form_schema_doc.dart';
import '../domain/form_validation.dart';
import '../domain/other_text.dart';
import '../domain/visible_when.dart';
import 'capture_augmentation.dart';
import 'counter_sequence_field.dart';
import 'form_session.dart';
import 'geo_point_field.dart';
import 'issue_l10n.dart';
import 'pictogram_registry.dart';
import 'repeatable_card_list.dart';

/// The field renderer registry (BUILD_PLAN 3.2): one contract widget →
/// one design-system control. Adding a tool never touches this file; adding
/// a *widget* to the contract adds one case.
///
/// Appearance is honoured where the document states it (`segmented`,
/// `tiles`, `dropdown`); where it does not, a 2–3 option choice becomes a
/// [BigSegmented] and anything longer a tile list, because "every choice
/// visible at once" beats a dropdown on a 5-inch screen in sunlight
/// (M-SYS-041).
class FieldView extends StatelessWidget {
  const FieldView({
    super.key,
    required this.session,
    required this.field,
    required this.scope,
    this.sectionId = '',
  });

  final FormSession session;
  final FieldSpec field;

  /// The payload object this field reads and writes — the top level, a
  /// group's object, or one repeatable item.
  final Map<String, dynamic> scope;

  final String sectionId;

  @override
  Widget build(BuildContext context) {
    // Skip logic, evaluated in this field's own scope (contract §6).
    if (!isVisible(field.visibleWhen, scope)) return const SizedBox.shrink();

    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final l10n = AppLocalizations.of(context);

    // A tool may re-word a field from other answers (MOB-05's reason prompt).
    // Everything below renders from the adapted spec, so the override reaches
    // the control, the heading and the error line without being threaded
    // through each of them.
    var spec = field;
    for (final augmentation in session.augmentations) {
      spec = augmentation.adapt(spec, session, l10n, hausa: hausa) ?? spec;
    }
    // A tool may declare that an answer is not the worker's to give (REP-07's
    // plan-derived identifiers). Checked *after* `adapt`, because that is the
    // only place it can be set, and before any control is built.
    if (spec.hiddenByTool) return const SizedBox.shrink();

    return _render(context, spec, hausa: hausa, l10n: l10n);
  }

  /// Everything below renders from [field] — the adapted spec, which is the
  /// document's own unless a tool changed it.
  Widget _render(
    BuildContext context,
    FieldSpec field, {
    required bool hausa,
    required AppLocalizations l10n,
  }) {
    final Widget control = switch (field.widget) {
      FieldWidget.group => _GroupCluster(
        session: session,
        field: field,
        parentScope: scope,
        sectionId: sectionId,
      ),
      // A tally is not a list of things to come back to (see the class note):
      // one household per page, two big steppers, swipe for the next. Every
      // other repeatable appearance is still a card list.
      FieldWidget.repeatableGroup
          when field.appearance == Appearance.counterSequence =>
        CounterSequenceField(
          session: session,
          field: field,
          scope: scope,
          sectionId: sectionId,
        ),
      FieldWidget.repeatableGroup => RepeatableCardList(
        session: session,
        field: field,
        scope: scope,
        sectionId: sectionId,
      ),
      FieldWidget.geoCascade => GeoPickerField(
        repository: session.references.geo,
        value: session.geoSelection(field),
        onChanged: (selection) =>
            session.writeGeoSelection(field, selection),
      ),
      FieldWidget.reference => field.isAnswerable
          ? _ReferenceField(
              session: session,
              field: field,
              scope: scope,
              hausa: hausa,
            )
          : _DeferredField(field: field, hausa: hausa),
      FieldWidget.selectOne || FieldWidget.selectMulti || FieldWidget.yesNo =>
        _ChoiceField(
          session: session,
          field: field,
          scope: scope,
          hausa: hausa,
        ),
      // A single month (REP-02's reporting month): the month control, not a day
      // picker whose day the `YYYY-MM` answer would discard.
      FieldWidget.date when field.appearance == Appearance.month => AppMonthField(
        label: field.labelFor(hausa: hausa),
        value: session.valueOf(field, scope) as String?,
        onChanged: (picked) => session.write(scope, field, picked),
        helper: field.helpFor(hausa: hausa),
      ),
      FieldWidget.date || FieldWidget.dateTime => AppDateField(
        label: field.labelFor(hausa: hausa),
        value: DateTime.tryParse(
          session.valueOf(field, scope) as String? ?? '',
        ),
        onChanged: (picked) => session.write(
          scope,
          field,
          picked.toIso8601String().substring(0, 10),
        ),
      ),
      // A count taken on foot: two big buttons beat a keypad (M-UI-004).
      FieldWidget.integer when field.appearance == Appearance.stepper =>
        CounterStepper(
          label: field.labelFor(hausa: hausa),
          value: (session.valueOf(field, scope) as num?)?.toInt() ??
              field.constraints.min?.toInt() ??
              0,
          min: field.constraints.min?.toInt() ?? 0,
          max: field.constraints.max?.toInt() ?? siblingCap(field, scope),
          onChanged: (value) => session.write(scope, field, value),
        ),
      // A `computed` field renders whatever its shared rule says (MOB-09's
      // score bars and ranking). An unknown rule id keeps the honest tile.
      FieldWidget.computed =>
        session.ruleFor(field)?.build(context, field, session, scope) ??
            _ComputedField(field: field, hausa: hausa),
      FieldWidget.geoPoint => GeoPointField(
        session: session,
        field: field,
        scope: scope,
      ),
      FieldWidget.dateRange => _DateRangeField(
        session: session,
        field: field,
        scope: scope,
        hausa: hausa,
      ),
      FieldWidget.photo ||
      FieldWidget.voiceNote ||
      FieldWidget.signature => _DeferredField(field: field, hausa: hausa),
      _ => _TextField(
        session: session,
        field: field,
        scope: scope,
        hausa: hausa,
      ),
    };

    // A group's children render their own errors, and a repeatable shows its
    // per-card ones on the cards — surfacing them out here would point at
    // the wrong screen.
    final own = session.showErrors && field.widget != FieldWidget.group
        ? session.validator
            .issuesForField(field, scope, sectionId: sectionId)
            .where((i) => i.itemIndex == null)
            .toList()
        : const <FieldIssue>[];

    // A computed field is not answerable, so the schema raises nothing for it;
    // its rule's own blocker is the only thing that can, and it has to appear
    // here or the worker is refused Submit with nothing on screen to fix.
    //
    // The same goes for a rule the *tool* carries (MOB-02's age ≥ 18): the gate
    // counts it, so the field has to be able to say it. Phase 7 shipped Section
    // H able to refuse Submit with nothing on screen to explain it; that is the
    // shape being avoided here.
    final blockers = <String>[
      if (session.showErrors) ...[
        if (field.widget == FieldWidget.computed)
          if (session.ruleFor(field)?.blocker(field, session, l10n)
              case final String blocker)
            blocker,
        for (final augmentation in session.augmentations)
          if (augmentation.blocks(field, scope, l10n) case final String blocker)
            blocker,
      ],
    ];

    // Read-only explanations a tool hangs off this field (MOB-05's quadrant
    // card). They follow the control and any error, so a blocking message is
    // never pushed below the fold by them.
    final below = <Widget>[
      for (final augmentation in session.augmentations)
        if (augmentation.below(context, field, session, scope)
            case final Widget extra)
          extra,
    ];

    // Answers this tool can offer for the field, which the worker takes by
    // tapping (MOB-11's core problem, MOB-12's root causes). Grouped by the
    // line that says where they came from — in practice one group per field.
    final offered = session.suggestionsFor(field, scope, l10n);

    if (own.isEmpty && below.isEmpty && blockers.isEmpty && offered.isEmpty) {
      return control;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        control,
        if (own.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          FieldErrorText(message: own.first.text(l10n)),
        ],
        for (final blocker in blockers) ...[
          const SizedBox(height: AppSpacing.xs),
          FieldErrorText(message: blocker),
        ],
        for (final source in _sourcesOf(offered)) ...[
          const SizedBox(height: AppSpacing.s),
          Builder(builder: (context) {
            final group = [
              for (final s in offered)
                if (s.source == source) s,
            ];
            return SuggestionChips(
              title: source,
              labels: [for (final s in group) s.label],
              onPicked: (i) => session.write(scope, field, group[i].value),
            );
          }),
        ],
        for (final extra in below) ...[
          const SizedBox(height: AppSpacing.m),
          extra,
        ],
      ],
    );
  }
}

/// Distinct suggestion sources, in the order the tools offered them.
List<String> _sourcesOf(List<FieldSuggestion> suggestions) {
  final seen = <String>[];
  for (final suggestion in suggestions) {
    if (!seen.contains(suggestion.source)) seen.add(suggestion.source);
  }
  return seen;
}

/// The one way a field explains itself when it blocks (FRD §6.3).
class FieldErrorText extends StatelessWidget {
  const FieldErrorText({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Icon(Icons.error_outline_rounded,
          size: 14, color: AppColors.statusAttention),
      const SizedBox(width: AppSpacing.chipGap),
      Expanded(
        child: Text(
          message,
          style:
              AppTextStyles.label.copyWith(color: AppColors.statusAttention),
        ),
      ),
    ],
  );
}

/// A field's title above a control that has no built-in label.
class FieldHeading extends StatelessWidget {
  const FieldHeading({super.key, required this.field, required this.hausa});

  final FieldSpec field;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final help = field.helpFor(hausa: hausa);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Deliberately the same treatment AppTextInput gives its label — a
        // field rendered from a published schema and one hand-built in Dart
        // must be indistinguishable on screen, or the seam between them
        // becomes visible to the worker.
        Text(
          field.labelFor(hausa: hausa),
          style: AppTextStyles.label.copyWith(color: AppColors.inkMuted),
        ),
        if (help != null)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              help,
              style: AppTextStyles.helper.copyWith(color: AppColors.inkMuted),
            ),
          ),
        const SizedBox(height: AppSpacing.chipGap),
      ],
    );
  }
}

/// Text, long text, email, phone, integer and decimal.
///
/// Stateful because the controller must outlive rebuilds: recreating it per
/// build (as the 3A renderer did) drops the cursor to position zero on every
/// keystroke.
class _TextField extends StatefulWidget {
  const _TextField({
    required this.session,
    required this.field,
    required this.scope,
    required this.hausa,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final bool hausa;

  @override
  State<_TextField> createState() => _TextFieldState();
}

class _TextFieldState extends State<_TextField> {
  late final TextEditingController _controller =
      TextEditingController(text: _external);

  /// Notifies the form when this box is **left**, not while it is being typed in.
  ///
  /// Writes stay silent per keystroke — a form that rebuilt mid-word is the reason
  /// they are silent — but something else on the screen may be derived from this
  /// answer, and it cannot show a stale figure for the rest of the session.
  /// REP-07's vial balance is the case: three boxes reconciling against each
  /// other, where a total that only caught up at Submit is a total nobody trusts.
  ///
  /// Focus loss is the honest boundary: it is when the worker has finished with
  /// this number, and it costs one rebuild per box rather than one per character.
  ///
  /// Done with a `Focus` wrapper in [build] rather than by threading a `FocusNode`
  /// through `AppTextInput`: the design-system control is shared by every text
  /// field in the app, and this is one tool's need.
  void _onFocusChange(bool hasFocus) {
    if (!hasFocus && mounted) widget.session.touch();
  }

  String get _external {
    final value = widget.session.valueOf(widget.field, widget.scope);
    if (value == null) return '';
    // A grouped integer is shown as the worker would write it (Phase 27); the
    // answer itself stays the plain number.
    if (_grouped && value is int) return ThousandsSeparatorInputFormatter.group('$value');
    return '$value';
  }

  bool get _isName =>
      widget.field.keyboard == FieldKeyboard.text &&
      (isNameField(widget.field.id) || isNameField(widget.field.property));

  bool get _grouped => widget.field.groupThousands && widget.field.widget == FieldWidget.integer;

  @override
  void didUpdateWidget(_TextField old) {
    super.didUpdateWidget(old);
    // An edit from elsewhere (a review jump, a preset seed) syncs in; the
    // worker's own typing already matches and is left alone.
    if (_external != _controller.text) _controller.text = _external;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// A **number** field notifies on every keystroke; text does not.
  ///
  /// The silence exists so a form cannot rebuild mid-word, and for prose that is
  /// right. A counter has no word to interrupt: it is one or two digits, and
  /// something on the screen is often derived from it — REP-07's vial balance
  /// reconciles three boxes against each other.
  ///
  /// Focus loss alone is not enough, which a handset showed and a widget test
  /// could not. `unfocus()` in a test fires `onFocusChange`; a worker hiding the
  /// keyboard does **not** — Android dismisses the IME and leaves the field
  /// focused. So the balance stayed a field behind: fill all three boxes and it
  /// still reflected the first two, and the last figure a supervisor types is the
  /// one they most want counted.
  bool get _isCounter =>
      widget.field.widget == FieldWidget.integer ||
      widget.field.widget == FieldWidget.decimal ||
      widget.field.keyboard == FieldKeyboard.numeric;

  void _save(Object? value) => widget.session
      .write(widget.scope, widget.field, value, silent: !_isCounter);

  @override
  Widget build(BuildContext context) =>
      Focus(onFocusChange: _onFocusChange, child: _input(context));

  Widget _input(BuildContext context) {
    final field = widget.field;
    final label = field.labelFor(hausa: widget.hausa);
    final helper = field.helpFor(hausa: widget.hausa);

    return switch (field.widget) {
      FieldWidget.phone => AppTextInput.phone(
        label: label,
        helper: helper,
        controller: _controller,
        validator: field.required
            ? Validators.compose([Validators.required, Validators.ngPhone])
            : Validators.ngPhone,
        onChanged: _save,
      ),
      FieldWidget.email => AppTextInput(
        label: label,
        helper: helper,
        controller: _controller,
        keyboardType: TextInputType.emailAddress,
        validator: field.required
            ? Validators.compose([Validators.required, Validators.email])
            : Validators.email,
        onChanged: _save,
      ),
      FieldWidget.integer => AppTextInput.number(
        label: label,
        helper: helper,
        controller: _controller,
        grouped: _grouped,
        // Bounds live in the schema (contract §7) — the keypad enforces
        // "whole number ≥ 0" and the form gate explains min/max. A grouped
        // box carries commas, so it is read through the formatter's digits.
        onChanged: (raw) => _save(int.tryParse(_grouped ? ThousandsSeparatorInputFormatter.digitsOf(raw) : raw)),
      ),
      FieldWidget.decimal => AppTextInput(
        label: label,
        helper: helper,
        controller: _controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onChanged: (raw) => _save(num.tryParse(raw)),
      ),
      FieldWidget.longText => AppTextInput.multiline(
        label: label,
        helper: helper,
        controller: _controller,
        onChanged: _save,
      ),
      _ => AppTextInput(
        label: label,
        helper: helper,
        controller: _controller,
        keyboardType: switch (field.keyboard) {
          FieldKeyboard.numeric => TextInputType.number,
          FieldKeyboard.phone => TextInputType.phone,
          FieldKeyboard.email => TextInputType.emailAddress,
          FieldKeyboard.text => TextInputType.text,
        },
        // A name is written as a name (Phase 27): `name`, `first_name`,
        // `full_name`, `head_name`, … — every word starts with a capital,
        // enforced by the formatter rather than left to the keyboard's hint.
        textCapitalization: _isName ? TextCapitalization.words : TextCapitalization.none,
        formatters: _isName ? const [CapitalizeWordsInputFormatter()] : null,
        validator: field.required ? Validators.required : null,
        onChanged: _save,
      ),
    };
  }
}

/// select_one, select_multi and yes_no.
class _ChoiceField extends StatelessWidget {
  const _ChoiceField({
    required this.session,
    required this.field,
    required this.scope,
    required this.hausa,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final bool hausa;

  bool get _multi => field.widget == FieldWidget.selectMulti;

  /// yes_no over a JSON-Schema boolean stores `true`/`false`; over an enum
  /// (or an untyped property) it stores the refdata codes, which is what
  /// skip logic compares against (`{"op":"eq","value":"yes"}`).
  bool get _storesBool =>
      field.widget == FieldWidget.yesNo && field.jsonType == 'boolean';

  List<OptionChoice> _choices() {
    if (field.widget != FieldWidget.yesNo) {
      // The answer this field already holds goes in, so an option retired since
      // it was given still has a tile to render in. `yes_no` needs none: it is
      // a fixed vocabulary, and refdata refuses to retire an item of one.
      final one = _selectedCode();
      return session.catalog.choicesFor(
        field,
        hausa: hausa,
        answered: _multi
            ? _selectedCodes().map(OtherText.codeOf)
            : [if (one != null) one],
      );
    }
    final listed = session.catalog.itemsOf('yes_no', hausa: hausa);
    if (listed.length >= 2) return listed;
    return [
      OptionChoice(code: 'yes', label: session.catalog.labelFor('yes', hausa: hausa)),
      OptionChoice(code: 'no', label: session.catalog.labelFor('no', hausa: hausa)),
    ];
  }

  Object? _stored(String code) => _storesBool ? code == 'yes' : code;

  String? _selectedCode() {
    final value = session.valueOf(field, scope);
    if (value == null) return null;
    if (_storesBool) return value == true ? 'yes' : 'no';
    return value is String ? value : null;
  }

  List<String> _selectedCodes() {
    final value = session.valueOf(field, scope);
    return value is List ? value.whereType<String>().toList() : const [];
  }

  @override
  Widget build(BuildContext context) {
    final choices = _choices();
    final heading = FieldHeading(field: field, hausa: hausa);

    // Pictograms per option (M-MOB02-020), all or nothing per list: an icon
    // beside four options out of eleven reads as "these four are a different
    // kind of thing". So the list gets them only when this build knows a glyph
    // for every code in it, which also means a list that grows a code loses
    // them until the registry catches up — visible, and the right way round.
    final glyphs = [for (final choice in choices) optionGlyph(choice.code)];
    final icons = glyphs.every((g) => g != null) ? glyphs : null;

    if (_multi) {
      final selected = _selectedCodes();
      final other = OtherText.markerIn(choices);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          heading,
          for (var i = 0; i < choices.length; i++) ...[
            ChoiceTile(
              label: choices[i].label,
              icon: icons?[i],
              selected: OtherText.isSelected(selected, choices[i].code),
              multiSelect: true,
              onTap: () => session.write(
                scope,
                field,
                OtherText.toggle(selected, choices[i].code),
              ),
            ),
            const SizedBox(height: AppSpacing.s),
          ],
          // "Others, specify" (M-MOB05-030). The companion appears only once
          // the Others tile is on, so the form does not ask for a detail
          // nobody chose to give.
          if (other != null && OtherText.isSelected(selected, other))
            _OtherTextField(
              key: ValueKey('other-${field.id}'),
              session: session,
              field: field,
              scope: scope,
              marker: other,
            ),
        ],
      );
    }

    final selected = _selectedCode();
    void pick(String code) => session.write(scope, field, _stored(code));

    // A long list stays a searchable row; the document asks for it, or the
    // list is simply too long to show whole.
    if (field.appearance == Appearance.dropdown || choices.length > 8) {
      return PickerRow(
        label: field.labelFor(hausa: hausa),
        helper: field.helpFor(hausa: hausa),
        selectionLabel: selected == null
            ? null
            : choices
                    .where((c) => c.code == selected)
                    .map((c) => c.label)
                    .firstOrNull ??
                session.catalog.labelFor(selected, hausa: hausa),
        load: () async =>
            [for (final c in choices) (value: c.code, name: c.label)],
        onPicked: (option) => pick(option.value),
      );
    }

    // 2–3 options: everything visible at once, ≥64 dp targets.
    final segmented = field.appearance == Appearance.segmented ||
        (field.appearance == Appearance.none && choices.length <= 3) ||
        field.widget == FieldWidget.yesNo;
    if (segmented && choices.length >= 2 && choices.length <= 3) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          heading,
          BigSegmented<String>(
            options: [
              for (final choice in choices)
                SegmentOption(value: choice.code, label: choice.label),
            ],
            value: selected,
            onChanged: pick,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        heading,
        for (var i = 0; i < choices.length; i++) ...[
          ChoiceTile(
            label: choices[i].label,
            icon: icons?[i],
            selected: selected == choices[i].code,
            onTap: () => pick(choices[i].code),
          ),
          const SizedBox(height: AppSpacing.s),
        ],
      ],
    );
  }
}

/// The free-text companion to an "Others" tile.
///
/// Stateful for the same reason [_TextField] is: the controller has to
/// outlive the rebuild each keystroke causes, or the cursor jumps home.
/// Writes are silent — the tile list above must not rebuild mid-word — and
/// land in the array through [OtherText.withText], so nothing outside the
/// field's own property is ever touched.
class _OtherTextField extends StatefulWidget {
  const _OtherTextField({
    super.key,
    required this.session,
    required this.field,
    required this.scope,
    required this.marker,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final String marker;

  @override
  State<_OtherTextField> createState() => _OtherTextFieldState();
}

class _OtherTextFieldState extends State<_OtherTextField> {
  late final TextEditingController _controller =
      TextEditingController(text: _external);

  List<String> get _selected {
    final value = widget.session.valueOf(widget.field, widget.scope);
    return value is List ? value.whereType<String>().toList() : const [];
  }

  String get _external => OtherText.textOf(_selected, widget.marker);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.s),
        child: AppTextInput(
          label: AppLocalizations.of(context).otherSpecify,
          controller: _controller,
          onChanged: (text) => widget.session.write(
            widget.scope,
            widget.field,
            OtherText.withText(_selected, widget.marker, text),
            silent: true,
          ),
        ),
      );
}

/// An entity picker over cached reference data (contract §5), cascading on
/// `parent_field` where the document declares one.
class _ReferenceField extends StatelessWidget {
  const _ReferenceField({
    required this.session,
    required this.field,
    required this.scope,
    required this.hausa,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final options = field.options;
    final parentField = options?.parentField;
    final parentCode = parentField == null ? null : scope[parentField] as String?;
    final code = session.valueOf(field, scope) as String?;

    return PickerRow(
      label: field.labelFor(hausa: hausa),
      helper: field.helpFor(hausa: hausa),
      enabled: parentField == null || parentCode != null,
      selectionLabel:
          code == null ? null : (session.referenceName(code) ?? code),
      load: () => session.references.optionsFor(
        options?.entity,
        parentCode: parentCode,
        projectId: session.projectId,
        tool: options?.tool,
        pendingSuffix: AppLocalizations.of(context).communityPendingReview,
      ),
      onPicked: (option) {
        session.rememberReferenceName(option.value, option.name);
        session.write(scope, field, option.value);
      },
    );
  }
}

/// A `group`: an inline cluster of fields writing into one payload object.
class _GroupCluster extends StatelessWidget {
  const _GroupCluster({
    required this.session,
    required this.field,
    required this.parentScope,
    required this.sectionId,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> parentScope;
  final String sectionId;

  @override
  Widget build(BuildContext context) {
    final hausa = Localizations.localeOf(context).languageCode == 'ha';
    final nested = session.groupScope(parentScope, field);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          field.labelFor(hausa: hausa),
          style: Theme.of(context)
              .textTheme
              .titleMedium
              ?.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.s),
        for (final child in field.children) ...[
          FieldView(
            session: session,
            field: child,
            scope: nested,
            sectionId: sectionId,
          ),
          const SizedBox(height: AppSpacing.l),
        ],
      ],
    );
  }
}

/// A `date_range` — two halves of one answer (contract §4, MOB-18's timeline).
///
/// **One field, one property, one object.** The value is
/// `{"start": ..., "end": ...}`, which is what makes a range a single answer
/// rather than two: only a control holding both halves can say that an end
/// precedes its start, and that is the one thing about a range worth checking. Two
/// separate fields would each be individually valid and jointly wrong.
///
/// The refusal is shown on the **end** half and does not block the write. A worker
/// filling a form top to bottom passes through the invalid state on the way to the
/// valid one, so refusing to record it would mean refusing every second keystroke;
/// the message names the problem and `FormValidator` decides whether Submit waits.
///
/// Three appearances, three controls, one stored shape:
///
/// * `month` — two [AppMonthField]s, `YYYY-MM` halves (MOB-18's timeline);
/// * `week` — one [AppWeekField]; a single tap writes the week's Monday and
///   Sunday as full dates, so the "end before start" case cannot arise (REP-01);
/// * none — two [AppDateField]s, full dates (REP-05's reporting period). This is
///   the branch the class's comment promised since phase 17 and nothing had
///   needed until now.
class _DateRangeField extends StatelessWidget {
  const _DateRangeField({
    required this.session,
    required this.field,
    required this.scope,
    required this.hausa,
  });

  final FormSession session;
  final FieldSpec field;
  final Map<String, dynamic> scope;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final raw = session.valueOf(field, scope);
    final value = raw is Map ? raw.cast<String, dynamic>() : const <String, dynamic>{};
    final start = value['start'] as String? ?? '';
    final end = value['end'] as String? ?? '';

    void write(String half, String picked) => session.write(
      scope,
      field,
      // A fresh map every time: mutating the stored one in place would be a write
      // the session cannot tell from no write at all.
      {'start': start, 'end': end, half: picked},
    );

    if (field.appearance == Appearance.week) {
      return AppWeekField(
        label: field.labelFor(hausa: hausa),
        start: start,
        end: end,
        onChanged: (monday, sunday) =>
            session.write(scope, field, {'start': monday, 'end': sunday}),
        helper: field.helpFor(hausa: hausa),
      );
    }

    final month = field.appearance == Appearance.month;
    final startAt = month ? AppDates.parseMonth(start) : AppDates.parseIsoDate(start);
    final endAt = month ? AppDates.parseMonth(end) : AppDates.parseIsoDate(end);
    final backwards = startAt != null && endAt != null && endAt.isBefore(startAt);
    final backwardsMessage =
        month ? l10n.fieldTimelineEndBeforeStart : l10n.fieldRangeEndBeforeStart;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          field.labelFor(hausa: hausa),
          style: AppTextStyles.label.copyWith(color: AppColors.inkMuted),
        ),
        const SizedBox(height: AppSpacing.chipGap),
        if (month) ...[
          AppMonthField(
            label: l10n.fieldRangeFrom,
            value: start,
            onChanged: (picked) => write('start', picked),
          ),
          const SizedBox(height: AppSpacing.stackGap),
          AppMonthField(
            label: l10n.fieldRangeTo,
            value: end,
            onChanged: (picked) => write('end', picked),
            helper: field.helpFor(hausa: hausa),
            error: backwards ? backwardsMessage : null,
          ),
        ] else ...[
          AppDateField(
            label: l10n.fieldRangeFrom,
            value: startAt,
            onChanged: (picked) => write('start', AppDates.formatIsoDate(picked)),
          ),
          const SizedBox(height: AppSpacing.stackGap),
          AppDateField(
            label: l10n.fieldRangeTo,
            value: endAt,
            onChanged: (picked) => write('end', AppDates.formatIsoDate(picked)),
          ),
          if (backwards) ...[
            const SizedBox(height: AppSpacing.chipGap),
            Text(
              backwardsMessage,
              style: AppTextStyles.label
                  .copyWith(color: AppColors.statusAttention),
            ),
          ] else if (field.helpFor(hausa: hausa) case final String help
              when help.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.chipGap),
            Text(
              help,
              style: AppTextStyles.label.copyWith(color: AppColors.inkMuted),
            ),
          ],
        ],
      ],
    );
  }
}

/// A field this build cannot capture yet — an honest tile, never a dead end
/// (see `FieldSpec.isAnswerable`).
class _DeferredField extends StatelessWidget {
  const _DeferredField({required this.field, required this.hausa});

  final FieldSpec field;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      leading: const Icon(Icons.hourglass_empty_rounded,
          color: AppColors.inkMuted),
      title: Text(field.labelFor(hausa: hausa)),
      subtitle: Text(l10n.fieldAvailableSoon),
      tileColor: AppColors.surfaceDim,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
      ),
    );
  }
}

/// A `computed` field: read-only, filled on device by a shared rule
/// (MOB-09's scoring lands in Phase 7 — the value shows here as soon as it
/// exists in the payload).
class _ComputedField extends StatelessWidget {
  const _ComputedField({required this.field, required this.hausa});

  final FieldSpec field;
  final bool hausa;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListTile(
      leading: const Icon(Icons.calculate_rounded, color: AppColors.inkMuted),
      title: Text(field.labelFor(hausa: hausa)),
      subtitle: Text(l10n.fieldComputed),
      tileColor: AppColors.surfaceDim,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusField),
      ),
    );
  }
}

/// `constraints.max_field` (contract §7): the sibling's current value as this
/// field's ceiling, or null when the document names none or the sibling is still
/// unanswered — an unanswered cap must not read as zero and freeze the control.
int? siblingCap(FieldSpec field, Map<String, dynamic> scope) {
  final sibling = field.constraints.maxField;
  if (sibling == null || sibling.isEmpty) return null;
  return (scope[sibling] as num?)?.toInt();
}
