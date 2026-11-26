enum EditKind {
  converted('converted'),
  kept('kept'),
  rewritten('rewritten'),
  skippedRaw('skipped-raw'),
  skippedRegexp('skipped-regexp'),
  skippedMapkey('skipped-mapkey'),
  skippedIndex('skipped-index');

  const EditKind(this.label);
  final String label;
  bool get skipped => this != converted && this != kept && this != rewritten;
}

/// A splice in the original source, using Dart/AST UTF-16 code unit offsets.
class TextChange {
  const TextChange(this.offset, this.end, this.before, this.after);

  final int offset;
  final int end;
  final String before;
  final String after;
  bool get changed => before != after;
}

class Edit extends TextChange {
  const Edit(
    this.file,
    this.line,
    this.kind,
    super.offset,
    super.end,
    super.before,
    super.after,
  );

  final String file;
  final int line;
  final EditKind kind;
}

class FileConversion {
  FileConversion(this.original, Iterable<TextChange> changes)
    : changes = List.unmodifiable(changes.where((change) => change.changed)) {
    final out = StringBuffer();
    var offset = 0;
    for (final change in this.changes) {
      if (change.offset < offset ||
          original.substring(change.offset, change.end) != change.before) {
        throw StateError('Invalid or overlapping edits at ${change.offset}');
      }
      out.write(original.substring(offset, change.offset));
      out.write(change.after);
      offset = change.end;
    }
    converted = (out..write(original.substring(offset))).toString();
  }

  final String original;
  late final String converted;
  final List<TextChange> changes;
  bool get changed => changes.isNotEmpty;
}

class ConversionResult {
  ConversionResult(
    Map<String, FileConversion> files,
    Iterable<Edit> edits,
    Iterable<String> warnings,
  ) : files = Map.unmodifiable(files),
      edits = List.unmodifiable(edits),
      warnings = List.unmodifiable(warnings);

  final Map<String, FileConversion> files;

  /// All Han-containing Dart spans considered, including skips and no-ops.
  final List<Edit> edits;
  final List<String> warnings;
}
