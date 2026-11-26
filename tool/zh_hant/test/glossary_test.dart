import 'dart:io';

import 'package:soundcore_zh_hant/zh_hant.dart';
import 'package:test/test.dart';

void main() {
  test(
    'longest key wins, identity keys guard, replacements are not rescanned',
    () {
      final glossary = Glossary.parse(
        '# note\n\n熱點名\t名稱\n熱點名稱\t熱點名稱\n名稱\tApp\n熱\t暖\n',
      );
      expect(glossary.apply('熱點名稱 熱點名 名稱 熱'), '熱點名稱 名稱 App 暖');
    },
  );

  test('duplicate keys fail even when the replacement agrees', () {
    expect(() => Glossary.parse('熱\t暖\n熱\t暖\n'), throwsFormatException);
  });

  test('every glossary key is unchanged by character-level s2t', () async {
    final glossary = Glossary.parse(
      File('taiwan_terms.tsv').readAsStringSync(),
    );
    final converted = await openCcBatch(glossary.terms.keys, 's2t.json');
    expect(
      converted.entries.where((entry) => entry.key != entry.value),
      isEmpty,
    );
  });
}
