import 'dart:convert';

import 'result.dart';

const iosInfoPlist = 'ios/Runner/Info.plist';
final _nonAsciiRun = RegExp(r'[^\x00-\x7f]+');

Iterable<Match> nativeSpans(String source) => _nonAsciiRun.allMatches(source);

// XML plist structure, ignoring comments and CDATA. Only keys directly in the
// top-level dictionary count, not matching names in a nested dict or array.
final _plistTokens = RegExp(
  r'<!--.*?-->|<!\[CDATA\[.*?\]\]>|<key\s*>(.*?)</key\s*>|<(\/)?(dict|array)\s*(/?)>',
  dotAll: true,
);
const _xml = HtmlEscape(HtmlEscapeMode.element);

TextChange? plistInsertion(String source, Map<String, Object> additions) {
  if (additions.isEmpty) return null;
  final existing = <String>{};
  Match? close;
  var depth = 0;
  for (final token in _plistTokens.allMatches(source)) {
    final key = token[1];
    if (key != null) {
      if (depth == 1) existing.add(key);
    } else if (token[3] != null && token[4] != '/') {
      if (token[2] == null) {
        depth++;
      } else if (--depth == 0 && token[3] == 'dict') {
        close = token;
        break;
      }
    } else if (depth == 0 && token[3] == 'dict') {
      final newline = _newline(source);
      final lines = _plistEntries(additions.entries, newline);
      return TextChange(
        token.start,
        token.end,
        token[0]!,
        '<dict>$newline$lines</dict>',
      );
    }
  }
  if (close == null) {
    throw FormatException(
      '$iosInfoPlist: cannot find the closing top-level </dict>',
    );
  }
  final missing = additions.entries.where(
    (entry) => !existing.contains(_xml.convert(entry.key)),
  );
  if (missing.isEmpty) return null;
  final newline = _newline(source);
  final lineStart = source.lastIndexOf(RegExp(r'[\r\n]'), close.start - 1) + 1;
  final ownLine = source.substring(lineStart, close.start).trim().isEmpty;
  final offset = ownLine ? lineStart : close.start;
  final insertion = _plistEntries(missing, newline);
  return TextChange(offset, offset, '', '${ownLine ? '' : newline}$insertion');
}

String _newline(String source) =>
    RegExp(r'\r\n|\r|\n').firstMatch(source)?[0] ?? '\n';

String _plistEntries(
  Iterable<MapEntry<String, Object>> entries,
  String newline,
) {
  final out = StringBuffer();
  for (final entry in entries) {
    final value = switch (entry.value) {
      true => '<true/>',
      false => '<false/>',
      final String value => '<string>${_xml.convert(value)}</string>',
      _ => throw FormatException('Invalid plist value for ${entry.key}'),
    };
    out.write(
      '\t<key>${_xml.convert(entry.key)}</key>$newline\t$value$newline',
    );
  }
  return out.toString();
}
