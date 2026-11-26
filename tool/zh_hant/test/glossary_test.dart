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

  test('ASCII replacements get a space next to Han characters only', () {
    final glossary = Glossary.parse(
      '安克錄音豆\tAnker 錄音豆\n本應用\t本 App\n無線區域網\tWi‑Fi\n到應用\t到 App 的\n',
    );
    expect(glossary.apply('請允許安克錄音豆使用'), '請允許 Anker 錄音豆使用');
    expect(glossary.apply('安克錄音豆'), 'Anker 錄音豆');
    expect(glossary.apply('啟用本應用後重試。'), '啟用本 App 後重試。');
    expect(glossary.apply('啟用本應用。'), '啟用本 App。');
    expect(glossary.apply('點選「無線區域網」'), '點選「Wi‑Fi」');
    expect(glossary.apply('已儲存到應用 Documents'), '已儲存到 App 的 Documents');
  });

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
