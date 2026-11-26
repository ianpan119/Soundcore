import 'dart:convert';

class Glossary {
  Glossary._(Map<String, String> terms)
    : terms = Map.unmodifiable(terms),
      _byFirst = {} {
    for (final key in terms.keys) {
      (_byFirst[key.codeUnitAt(0)] ??= []).add(key);
    }
    for (final keys in _byFirst.values) {
      keys.sort((a, b) => b.length.compareTo(a.length));
    }
  }

  factory Glossary.parse(String tsv) {
    final terms = <String, String>{};
    var lineNumber = 0;
    for (final line in const LineSplitter().convert(tsv)) {
      lineNumber++;
      if (line.trim().isEmpty || line.startsWith('#')) continue;
      final fields = line.split('\t');
      if (fields.length != 2 || fields.first.isEmpty) {
        throw FormatException(
          'Glossary line $lineNumber: expected key<TAB>value',
        );
      }
      final [key, value] = fields;
      if (terms.containsKey(key)) {
        throw FormatException('Glossary line $lineNumber: duplicate key $key');
      }
      terms[key] = value;
    }
    return Glossary._(terms);
  }

  final Map<String, String> terms;
  final Map<int, List<String>> _byFirst;

  /// Replaces glossary keys in [text]. A replacement that begins or ends with
  /// an ASCII letter or digit (e.g. `App`) gets a space next to an adjacent Han
  /// character, following the usual Taiwan CJK/Latin spacing.
  String apply(String text) {
    final out = StringBuffer();
    var unchanged = 0;
    var offset = 0;
    var last = '';
    void write(String chunk) {
      if (chunk.isEmpty) return;
      out.write(chunk);
      last = String.fromCharCode(chunk.runes.last);
    }

    while (offset < text.length) {
      final keys = _byFirst[text.codeUnitAt(offset)];
      String? match;
      if (keys != null) {
        for (final key in keys) {
          if (text.startsWith(key, offset)) {
            match = key;
            break;
          }
        }
      }
      if (match == null) {
        offset++;
      } else {
        write(text.substring(unchanged, offset));
        var value = terms[match]!;
        final next = offset + match.length;
        if (value != match) {
          if (_startsAlnum.hasMatch(value) && _han.hasMatch(last)) {
            value = ' $value';
          }
          if (_endsAlnum.hasMatch(value) &&
              _han.hasMatch(_charAt(text, next))) {
            value = '$value ';
          }
        }
        write(value);
        offset = next;
        unchanged = offset;
      }
    }
    return (out..write(text.substring(unchanged))).toString();
  }
}

final _han = RegExp(r'^\p{Script=Han}$', unicode: true);
final _startsAlnum = RegExp(r'^[A-Za-z0-9]');
final _endsAlnum = RegExp(r'[A-Za-z0-9]$');

String _charAt(String text, int index) {
  if (index >= text.length) return '';
  final unit = text.codeUnitAt(index);
  final pair = unit >= 0xd800 && unit <= 0xdbff && index + 1 < text.length;
  return text.substring(index, index + (pair ? 2 : 1));
}
