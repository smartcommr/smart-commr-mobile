import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_commr/features/capture/domain/form_schema_doc.dart';
import 'package:smart_commr/features/communities/presentation/community_profile_augmentation.dart';

/// MOB-04's estimated population shows commas as it is typed, against the
/// published document; the tool's other fields are left as published.
void main() {
  test('only MOB-04 estimated population is grouped', () async {
    final raw = await File('test/golden/rendering/documents/mob04_community.v2.json').readAsString();
    final doc = FormSchemaDoc.parse(jsonDecode(raw) as Map<String, dynamic>);
    const aug = CommunityProfileAugmentation();

    expect(aug.handles('mob04_community'), isTrue);
    expect(aug.handles('rep05_activity'), isFalse);

    final population = doc.fields.firstWhere((f) => f.property == 'estimated_population');
    expect(population.groupThousands, isFalse);
    expect(CommunityProfileAugmentation.groupPopulation(population)?.groupThousands, isTrue);

    for (final other in doc.fields.where((f) => f.property != 'estimated_population')) {
      expect(CommunityProfileAugmentation.groupPopulation(other), isNull, reason: other.id);
    }
  });
}
