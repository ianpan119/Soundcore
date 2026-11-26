import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:soundcore_zh_hant/zh_hant.dart';
import 'package:test/test.dart';

void main() {
  test('dry runs are read-only; apply changes only selected files', () async {
    final directory = await Directory.systemTemp.createTemp('zh-hant-test-');
    addTearDown(() => directory.delete(recursive: true));
    final root = directory.path;
    const plist = 'ios/Runner/Info.plist';
    final sources = {
      'lib/sub/words.dart': '\uFEFFfinal a = "设备";\r\n',
      'lib/ascii.dart': 'final a = "ASCII";\r\n',
      plist:
          '<?xml version="1.0"?>\r\n<plist><dict>\r\n'
          '\t<key>Already</key>\r\n\t<false/>\r\n'
          '\t<key>Nested</key>\r\n\t<dict><key>Flag</key><false/></dict>\r\n'
          '\t<!-- <key>Other</key> -->\r\n'
          '\t<key>Name</key>\r\n\t<string>安克录音豆</string>\r\n'
          '</dict>\r\n</plist>\r\n',
      'native.swift': 'let value = "安克录音豆 😀 后台"\r\n',
      'unselected.dart': "final a = '设备';\r\n",
    };
    for (final entry in sources.entries) {
      final file = File(p.join(root, entry.key));
      file.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
    }
    final asciiFile = File(p.join(root, 'lib/ascii.dart'));
    final time = DateTime.utc(2000);
    asciiFile.setLastModifiedSync(time);
    final config = Config(
      dartDirs: ['lib'],
      nativeFiles: [plist, 'native.swift', 'missing.xml'],
      glossary: Glossary.parse('安克錄音豆\tAnker 錄音豆\n後臺\t背景\n'),
      iosInfoPlistAdd: {
        'Already': true,
        'Flag': true,
        'Other': 'a<&',
        'No': false,
      },
    );
    final dry = await convertRepo(root, config);
    for (final entry in sources.entries) {
      expect(
        File(p.join(root, entry.key)).readAsBytesSync(),
        entry.value.codeUnitsToUtf8,
      );
    }
    expect(dry.warnings.single, contains('missing.xml'));
    final applied = await convertRepo(root, config, write: true);
    expect(applied.files.keys, orderedEquals(dry.files.keys));
    expect(
      applied.files['lib/sub/words.dart']!.converted,
      '\uFEFFfinal a = "裝置";\r\n',
    );
    expect(
      applied.files['native.swift']!.converted,
      'let value = "Anker 錄音豆 😀 背景"\r\n',
    );
    expect(
      applied.files[plist]!.converted,
      sources[plist]!
          .replaceFirst('安克录音豆', 'Anker 錄音豆')
          .replaceFirst(
            '</dict>\r\n</plist>',
            '\t<key>Flag</key>\r\n\t<true/>\r\n'
                '\t<key>Other</key>\r\n\t<string>a&lt;&amp;</string>\r\n'
                '\t<key>No</key>\r\n\t<false/>\r\n</dict>\r\n</plist>',
          ),
    );
    for (final entry in applied.files.entries) {
      expect(
        File(p.join(root, entry.key)).readAsBytesSync(),
        entry.value.converted.codeUnitsToUtf8,
      );
    }
    expect(asciiFile.lastModifiedSync().toUtc(), time);
    expect(
      File(p.join(root, 'unselected.dart')).readAsStringSync(),
      sources['unselected.dart'],
    );
    final second = await convertRepo(root, config, write: true);
    expect(second.files.values.where((file) => file.changed), isEmpty);
  });
}

extension on String {
  List<int> get codeUnitsToUtf8 => utf8.encode(this);
}
