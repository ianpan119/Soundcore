import 'package:soundcore_zh_hant/zh_hant.dart';
import 'package:test/test.dart';

void main() {
  const file = 'lib/main.dart';

  test(
    'converts only eligible source spans, including nested interpolation',
    () async {
      const source = r"""
// 设置 and 好设备 stay in comments.
final plain = '设置';
final interpolation = '设备 $device: ${pick('权限', 42)} 连接超时';
final adjacent = '设备' '权限';
final multi = '''设置
设备
''';
final raw = r'权限';
final regex = RegExp('设备');
final interpolatedRegex = new RegExp('权限$device' '设备');
final constantRegex = const RegExp('设备');
final map = {'设备': '设备', '设备$device': '权限'};
final indexed = json['设备' '权限'];
final kept = '录音';
final rewritten = RegExp(r'^说话人\s+([^：\r\n]+)：');
final ascii = 'hello\nworld'; /* 设备 */
""";
      const expected = r"""
// 设置 and 好设备 stay in comments.
final plain = '設定';
final interpolation = '裝置 $device: ${pick('權限', 42)} 連線逾時';
final adjacent = '裝置' '權限';
final multi = '''設定
裝置
''';
final raw = r'权限';
final regex = RegExp('设备');
final interpolatedRegex = new RegExp('权限$device' '设备');
final constantRegex = const RegExp('设备');
final map = {'设备': '裝置', '设备$device': '權限'};
final indexed = json['设备' '权限'];
final kept = '录音';
final rewritten = RegExp(r'^(?:说话人|說話人|說話者)\s+([^：\r\n]+)：');
final ascii = 'hello\nworld'; /* 设备 */
""";
      final result = await convertSources(
        {file: source.replaceAll('\n', '\r\n')},
        Config(
          glossary: Glossary.parse('超時\t逾時\n許可權\t權限\n'),
          keep: {(file, "'录音'")},
          rewrite: {
            (file, r"r'^说话人\s+([^：\r\n]+)：'"):
                r"r'^(?:说话人|說話人|說話者)\s+([^：\r\n]+)：'",
          },
        ),
      );
      expect(result.files[file]!.converted, expected.replaceAll('\n', '\r\n'));
      expect(result.warnings, isEmpty);
      expect(
        result.edits.map((edit) => edit.kind.name),
        unorderedEquals([
          ...List.filled(9, 'converted'),
          'skippedRaw',
          ...List.filled(4, 'skippedRegexp'),
          ...List.filled(2, 'skippedMapkey'),
          ...List.filled(2, 'skippedIndex'),
          'kept',
          'rewritten',
        ]),
      );
      final first = result.edits.first;
      expect(first.line, 2);
      expect(
        result.files[file]!.original.substring(first.offset, first.end),
        first.before,
      );
    },
  );

  test(
    'matches whole interpolated literals, and rewrite takes precedence',
    () async {
      const rewritten = r"'设备${lookup('权限')}'";
      const kept = r"'设置 $label 设备'";
      final result = await convertSources(
        {file: 'final a = $rewritten; final b = $kept;'},
        Config(
          keep: {(file, rewritten), (file, kept)},
          rewrite: {(file, rewritten): "'固定裝置'"},
        ),
      );
      expect(
        result.files[file]!.converted,
        "final a = '固定裝置'; final b = $kept;",
      );
      expect(
        result.edits
            .where((edit) => edit.kind == EditKind.rewritten)
            .single
            .before,
        rewritten,
      );
    },
  );

  test('missing rewrites fail; missing keeps warn', () async {
    await expectLater(
      convertSources({
        file: "final a = '设备';",
      }, Config(rewrite: {(file, "'設定'"): "'改寫'"})),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Unmatched rewrite'),
        ),
      ),
    );
    final result = await convertSources({
      file: "final a = 1;",
    }, Config(keep: {(file, "'設定'")}));
    expect(result.warnings.single, contains('Unmatched keep'));
  });

  test(
    'rejects Dart parse errors instead of converting broken input',
    () async {
      await expectLater(
        convertSources({file: "final a = '设备' + ;"}, Config()),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains(file),
          ),
        ),
      );
    },
  );
}
