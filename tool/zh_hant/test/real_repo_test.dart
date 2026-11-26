import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:soundcore_zh_hant/zh_hant.dart';
import 'package:test/test.dart';

final _han = RegExp(r'\p{Script=Han}', unicode: true);
final _nonAscii = RegExp(r'[^\x00-\x7f]');

class _Literals extends RecursiveAstVisitor<void> {
  final parts = <AstNode>[];
  final interpolations = <StringInterpolation>[];

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) => parts.add(node);

  @override
  void visitInterpolationString(InterpolationString node) => parts.add(node);

  @override
  void visitStringInterpolation(StringInterpolation node) {
    interpolations.add(node);
    super.visitStringInterpolation(node);
  }
}

_Literals _literals(String path, String content) {
  final result = parseString(
    path: path,
    content: content,
    throwIfDiagnostics: false,
  );
  expect(result.errors, isEmpty, reason: path);
  final visitor = _Literals();
  result.unit.accept(visitor);
  return visitor;
}

void main() {
  const root = '../..';
  late Config config;
  late ConversionResult result;
  String text(String path) => result.files[path]!.converted;

  setUpAll(() async {
    config = Config.load(root);
    result = await convertRepo(root, config, write: false);
  });

  test(
    'real repo changes only recorded spans, and Dart changes are AST literals with Han',
    () {
      expect(result.warnings, isEmpty);
      expect(result.files.values.where((file) => file.changed), isNotEmpty);
      for (final entry in result.files.entries) {
        final path = entry.key;
        final file = entry.value;
        expect(
          File('$root/$path').readAsBytesSync(),
          utf8.encode(file.original),
          reason: path,
        );
        if (!file.changed) continue;
        var reconstructed = file.original;
        for (final change in file.changes.reversed) {
          expect(
            file.original.substring(change.offset, change.end),
            change.before,
            reason: path,
          );
          reconstructed = reconstructed.replaceRange(
            change.offset,
            change.end,
            change.after,
          );
        }
        expect(
          utf8.encode(reconstructed),
          utf8.encode(file.converted),
          reason: path,
        );
        if (!path.endsWith('.dart')) continue;

        final nodes = _literals(path, file.original);
        final parts = {for (final node in nodes.parts) (node.offset, node.end)};
        final whole = {
          for (final node in nodes.interpolations) (node.offset, node.end),
        };
        for (final change in file.changes.cast<Edit>()) {
          final location = '$path:${change.line}';
          expect(_han.hasMatch(change.before), isTrue, reason: location);
          final range = (change.offset, change.end);
          switch (change.kind) {
            case EditKind.converted:
              expect(parts, contains(range), reason: location);
            case EditKind.rewritten:
              expect({...parts, ...whole}, contains(range), reason: location);
            default:
              fail('Unexpected changed edit at $location (${change.kind})');
          }
        }
      }
    },
  );

  test(
    'protocol, crypto and BLE constants have no Han literals and stay byte-identical',
    () {
      final crypto = result.files.keys.where(
        (path) => path.startsWith('lib/crypto/'),
      );
      expect(crypto, isNotEmpty);
      for (final path in [
        'lib/protocol/commands.dart',
        'lib/protocol/frame.dart',
        'lib/ble/uuids.dart',
        ...crypto,
      ]) {
        final file = result.files[path]!;
        final ast = _literals(path, file.original);
        final han = ast.parts
            .map((node) => file.original.substring(node.offset, node.end))
            .where(_han.hasMatch);
        expect(han, isEmpty, reason: path);
        expect(
          utf8.encode(file.converted),
          utf8.encode(file.original),
          reason: path,
        );
      }
    },
  );

  test(
    'ASCII-only literal sources are unchanged in protocol, BLE, Wi-Fi and crypto',
    () {
      for (final directory in ['protocol', 'ble', 'wifi', 'crypto']) {
        final files = result.files.entries.where(
          (entry) => entry.key.startsWith('lib/$directory/'),
        );
        expect(files, isNotEmpty, reason: directory);
        for (final entry in files) {
          final path = entry.key;
          Iterable<String> asciiLiterals(String source) {
            final nodes = _literals(path, source);
            final ranges = [...nodes.parts, ...nodes.interpolations]
              ..sort(
                (a, b) => a.offset.compareTo(b.offset) != 0
                    ? a.offset.compareTo(b.offset)
                    : a.end.compareTo(b.end),
              );
            return ranges
                .map((node) => source.substring(node.offset, node.end))
                .where((literal) => !_nonAscii.hasMatch(literal));
          }

          expect(
            asciiLiterals(entry.value.converted),
            orderedEquals(asciiLiterals(entry.value.original)),
            reason: path,
          );
        }
      }
    },
  );

  test(
    'BLE keeps Simplified matching text and the speaker regex accepts legacy prefixes',
    () {
      expect(text('lib/ble/advertisement.dart'), contains("'录音'"));
      expect(
        text('lib/ai/stt_types.dart'),
        contains(r"r'^(?:说话人|說話人|說話者)\s+([^：\r\n]+)：'"),
      );
      expect(
        result.edits.singleWhere((edit) => edit.kind == EditKind.kept).before,
        "'录音'",
      );
      expect(
        result.edits
            .singleWhere((edit) => edit.kind == EditKind.rewritten)
            .file,
        'lib/ai/stt_types.dart',
      );
    },
  );

  test('real UI uses exact Taiwan wording', () {
    const settings = 'lib/ui/screens/settings_screen.dart';
    const ble = 'lib/ble/ble_service.dart';
    const samples = {
      'lib/main.dart': ["'Anker 錄音豆'"],
      'lib/ui/shell.dart': ["'設定'"],
      settings: ["'語音與翻譯'", "'錄音結束後產生文字'", "'搜尋語言或代碼'"],
      ble: [
        "'連線逾時。請靠近裝置後重試。'",
        "'藍牙權限被拒絕。請允許 Anker 錄音豆使用藍牙後重試。'",
        "'系統設定 → 隱私權與安全性 → 藍牙 → 啟用本 App 後重試。'",
        "'若仍卡住：完全結束 App 後重開（macOS 權限提示）。'",
      ],
      'lib/ui/widgets/litellm_settings.dart': ["'LiteLLM 網址'"],
      'lib/ui/screens/device_screen.dart': ["'配對綁定'", "'恢復原廠設定'"],
      'lib/ui/screens/files_screen.dart': ["'尚無本機錄音'", "'下拉重新整理錄音清單。'"],
    };
    for (final entry in samples.entries) {
      for (final literal in entry.value) {
        expect(text(entry.key), contains(literal), reason: entry.key);
      }
    }
    expect(text(settings), isNot(contains('设置')));
    expect(text(ble), isNot(contains('許可權')));
  });

  test(
    'no eligible Mainland glossary terms survive in converted Dart spans',
    () {
      final terms = config.glossary.terms;
      final keys = terms.keys.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      final matcher = RegExp(keys.map(RegExp.escape).join('|'));
      final offenders = <String>[];
      for (final edit in result.edits.where(
        (edit) => edit.kind == EditKind.converted,
      )) {
        // An identity guard masks the shorter key deliberately contained in it.
        for (final match in matcher.allMatches(edit.after)) {
          final key = match[0]!;
          if (terms[key] != key)
            offenders.add('${edit.file}:${edit.line}: $key in ${edit.after}');
        }
      }
      expect(offenders, isEmpty, reason: offenders.join('\n'));
    },
  );

  test('every converted Dart span is already Traditional under s2t', () async {
    final spans = result.edits.where((edit) => edit.kind == EditKind.converted);
    final verified = await openCcBatch(
      spans.map((edit) => edit.after),
      's2t.json',
    );
    final offenders = spans
        .where((edit) => verified[edit.after] != edit.after)
        .map(
          (edit) =>
              '${edit.file}:${edit.line}: ${edit.after} → ${verified[edit.after]}',
        )
        .toList();
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('native iOS text and mixed localization are present', () {
    final plist = text('ios/Runner/Info.plist');
    for (final key in ['CFBundleDisplayName', 'CFBundleName']) {
      expect(plist, matches('<key>$key</key>\\s*<string>Anker 錄音豆</string>'));
    }
    expect(
      plist,
      matches(r'<key>CFBundleAllowMixedLocalizations</key>\s*<true/>'),
    );
    expect(text('ios/Runner/AppleSpeechBridge.swift'), contains('準備翻譯語言'));
  });
}
