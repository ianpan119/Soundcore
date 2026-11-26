import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/diagnostic/diagnostic.dart';

import 'config.dart';
import 'result.dart';

final _han = RegExp(r'\p{Script=Han}', unicode: true);
final _regexpCall = RegExp(r'^(const\s+|new\s+)?RegExp\s*\(');

ParseStringResult parseDart(String file, String source) {
  // The analyzer scanner does not accept an initial UTF-8 BOM. Keep offsets
  // aligned with the original (which retains it) by parsing a space instead.
  final content = source.startsWith('\uFEFF')
      ? ' ${source.substring(1)}'
      : source;
  final parse = parseString(
    content: content,
    path: file,
    throwIfDiagnostics: false,
  );
  final errors = parse.errors.where(
    (error) => error.severity == Severity.error,
  );
  if (errors.isNotEmpty) {
    final messages = errors.map((error) {
      final loc = parse.lineInfo.getLocation(error.offset);
      return '$file:${loc.lineNumber}:${loc.columnNumber}: ${error.message}';
    });
    throw FormatException('Dart parse errors:\n${messages.join('\n')}');
  }
  return parse;
}

class DartSpans extends RecursiveAstVisitor<void> {
  DartSpans(
    this.file,
    this.source,
    this.config,
    this.unmatchedKeep,
    this.unmatchedRewrite,
  ) : parsed = parseDart(file, source);

  final String file;
  final String source;
  final Config config;
  final Set<LiteralKey> unmatchedKeep;
  final Set<LiteralKey> unmatchedRewrite;
  final ParseStringResult parsed;
  final edits = <Edit>[];

  List<Edit> collect() {
    parsed.unit.accept(this);
    return edits..sort((a, b) => a.offset.compareTo(b.offset));
  }

  String _text(AstNode node) => source.substring(node.offset, node.end);

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    final before = _text(node);
    if (!_han.hasMatch(before)) return;
    final key = (file, before);
    if (!_rewrite(node, key)) {
      _record(node, _kind(node, key), before);
    }
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    final key = (file, _text(node));
    // A whole-literal rewrite owns this range, including nested expressions.
    if (!_han.hasMatch(key.$2) || !_rewrite(node, key)) {
      super.visitStringInterpolation(node);
    }
  }

  @override
  void visitInterpolationString(InterpolationString node) {
    final before = _text(node);
    if (!_han.hasMatch(before)) return;
    final literal = node.parent! as StringInterpolation;
    _record(node, _kind(literal, (file, _text(literal))), before);
  }

  bool _rewrite(AstNode node, LiteralKey key) {
    unmatchedKeep.remove(key);
    final replacement = config.rewrite[key];
    if (replacement == null) return false;
    unmatchedRewrite.remove(key);
    _record(node, EditKind.rewritten, key.$2, replacement);
    return true;
  }

  EditKind _kind(SingleStringLiteral node, LiteralKey key) {
    if (config.keep.contains(key)) return EditKind.kept;
    if (node.isRaw) return EditKind.skippedRaw;
    // Unwrap only string concatenation/grouping, not expressions inside ${...}.
    AstNode expression = node;
    var parent = expression.parent;
    while (parent is AdjacentStrings || parent is ParenthesizedExpression) {
      expression = parent!;
      parent = expression.parent;
    }
    if (parent is ArgumentList &&
        _regexpCall.hasMatch(parent.parent?.toSource() ?? '')) {
      return EditKind.skippedRegexp;
    }
    if (parent is MapLiteralEntry && identical(parent.key, expression)) {
      return EditKind.skippedMapkey;
    }
    if (parent is IndexExpression && identical(parent.index, expression)) {
      return EditKind.skippedIndex;
    }
    return EditKind.converted;
  }

  void _record(AstNode node, EditKind kind, String before, [String? after]) {
    edits.add(
      Edit(
        file,
        parsed.lineInfo.getLocation(node.offset).lineNumber,
        kind,
        node.offset,
        node.end,
        before,
        after ?? before,
      ),
    );
  }
}
