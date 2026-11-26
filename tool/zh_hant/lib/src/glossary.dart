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

  String apply(String text) {
    final out = StringBuffer();
    var unchanged = 0;
    var offset = 0;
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
        out.write(text.substring(unchanged, offset));
        out.write(terms[match]);
        offset += match.length;
        unchanged = offset;
      }
    }
    return (out..write(text.substring(unchanged))).toString();
  }
}
