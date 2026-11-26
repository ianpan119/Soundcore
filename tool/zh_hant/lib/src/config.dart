import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'glossary.dart';

/// Exact source text (including quotes) plus the slash-separated repo path.
typedef LiteralKey = (String file, String literal);

class Config {
  Config({
    this.openCcConfig = 's2twp.json',
    Glossary? glossary,
    this.dartDirs = const ['lib', 'test'],
    this.nativeFiles = const [],
    this.keep = const {},
    this.rewrite = const {},
    this.iosInfoPlistAdd = const {},
  }) : glossary = glossary ?? Glossary.parse('');

  static Config load(String root) {
    final directory = p.join(root, 'tool', 'zh_hant');
    final data = _map(
      loadYaml(File(p.join(directory, 'zh_hant.yaml')).readAsStringSync()),
      'config',
    );
    final keep = <LiteralKey>{};
    final rewrite = <LiteralKey, String>{};
    for (final section in ['keep', 'rewrite']) {
      for (final row in _list(data[section], section)) {
        final entry = _map(row, section);
        final file = repoPath(entry['file'], '$section.file');
        final literal = _string(entry['literal'], '$section.literal');
        final key = (file, literal);
        if (section == 'keep' ? !keep.add(key) : rewrite.containsKey(key)) {
          throw FormatException('Duplicate $section entry: $file: $literal');
        }
        if (section == 'rewrite') {
          rewrite[key] = _string(entry['replacement'], '$section.replacement');
        }
      }
    }
    final plist = <String, Object>{};
    if (data.containsKey('ios_info_plist_add')) {
      for (final entry in _map(
        data['ios_info_plist_add'],
        'ios_info_plist_add',
      ).entries) {
        final key = _string(entry.key, 'plist key');
        final value = entry.value;
        if (value is! bool && value is! String) {
          throw FormatException(
            'ios_info_plist_add.$key must be a boolean or string',
          );
        }
        plist[key] = value as Object;
      }
    }
    final glossaryPath = repoPath(data['glossary'], 'glossary');
    return Config(
      openCcConfig: _string(data['opencc_config'], 'opencc_config'),
      glossary: Glossary.parse(
        File(p.join(directory, glossaryPath)).readAsStringSync(),
      ),
      dartDirs: _list(
        data['dart'],
        'dart',
      ).map((item) => repoPath(item, 'dart')).toList(),
      nativeFiles: _list(
        data['native'],
        'native',
      ).map((item) => repoPath(item, 'native')).toList(),
      keep: keep,
      rewrite: rewrite,
      iosInfoPlistAdd: plist,
    );
  }

  final String openCcConfig;
  final Glossary glossary;
  final List<String> dartDirs;
  final List<String> nativeFiles;
  final Set<LiteralKey> keep;
  final Map<LiteralKey, String> rewrite;
  final Map<String, Object> iosInfoPlistAdd;
}

String _string(Object? value, String field) {
  if (value is String && value.isNotEmpty) return value;
  throw FormatException('$field must be a non-empty string');
}

String repoPath(Object? value, String field) {
  final path = _string(value, field);
  if (path.contains('\\') ||
      path.contains(':') ||
      path.split('/').any((part) => ['', '.', '..'].contains(part))) {
    throw FormatException(
      '$field must be a slash-separated repo-relative path: $path',
    );
  }
  return path;
}

Map<Object?, Object?> _map(Object? value, String field) {
  if (value is Map<Object?, Object?>) return value;
  throw FormatException('$field must be a mapping');
}

List<Object?> _list(Object? value, String field) {
  if (value == null) return const [];
  if (value is List<Object?>) return value;
  throw FormatException('$field must be a list');
}
