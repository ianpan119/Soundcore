import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const _lf = '\uE000';
const _cr = '\uE001';
const _escape = '\uE002';
final _encodePattern = RegExp('[\n\r$_lf$_cr$_escape\uFEFF]');
final _decodePattern = RegExp('$_escape[0123]|[$_lf$_cr]');

String _encode(String text) => text.replaceAllMapped(_encodePattern, (m) {
  return switch (m[0]) {
    '\n' => _lf,
    '\r' => _cr,
    _lf => '${_escape}0',
    _cr => '${_escape}1',
    _escape => '${_escape}2',
    _ => '${_escape}3', // A UTF-8 BOM must not be stripped by OpenCC.
  };
});

String _decode(String text) => text.replaceAllMapped(_decodePattern, (m) {
  return switch (m[0]) {
    _lf => '\n',
    _cr => '\r',
    '${_escape}0' => _lf,
    '${_escape}1' => _cr,
    '${_escape}2' => _escape,
    _ => '\uFEFF',
  };
});

/// Converts unique spans in one OpenCC invocation, with one span per line.
Future<Map<String, String>> openCcBatch(
  Iterable<String> spans,
  String config,
) async {
  final unique = spans.toSet().toList();
  final temp = await Directory.systemTemp.createTemp('soundcore-opencc-');
  try {
    final input = File(p.join(temp.path, 'input.txt'));
    final output = File(p.join(temp.path, 'output.txt'));
    await input.writeAsString(
      unique.map((span) => '${_encode(span)}\n').join(),
    );
    final ProcessResult result;
    try {
      result = await Process.run(
        'opencc',
        ['-c', config, '-i', input.path, '-o', output.path],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
    } on ProcessException catch (error) {
      throw StateError(
        'Could not start opencc. Install the OpenCC CLI and '
        'make sure opencc is on PATH (e.g. brew install opencc). ${error.message}',
      );
    }
    if (result.exitCode != 0) {
      throw StateError(
        'opencc -c $config exited ${result.exitCode}: ${result.stderr}',
      );
    }
    final lines = await output.readAsLines();
    if (lines.length != unique.length) {
      throw StateError(
        'opencc returned ${lines.length} lines for ${unique.length} spans',
      );
    }
    return {
      for (var i = 0; i < unique.length; i++) unique[i]: _decode(lines[i]),
    };
  } finally {
    await temp.delete(recursive: true);
  }
}
