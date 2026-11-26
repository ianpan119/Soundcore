import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'dart_spans.dart';
import 'native.dart';
import 'opencc.dart';
import 'result.dart';

final _nonAscii = RegExp(r'[^\x00-\x7f]');

/// Converts preselected sources without reading or writing repository files.
/// Keys are repo-relative, slash-separated paths. Offsets refer to originals.
Future<ConversionResult> convertSources(
  Map<String, String> sources,
  Config config,
) async {
  final unmatchedKeep = config.keep.toSet();
  final unmatchedRewrite = config.rewrite.keys.toSet();
  final warnings = <String>[];
  final dart = <String, List<Edit>>{};
  final native = <String, List<Match>>{};
  final spans = <String>{};
  final files = sources.keys.toList()..sort();
  final nativeTargets = config.nativeFiles.toSet();
  if (config.iosInfoPlistAdd.isNotEmpty) nativeTargets.add(iosInfoPlist);
  for (final path in nativeTargets) {
    if (!sources.containsKey(path)) warnings.add('Missing native file: $path');
  }
  for (final file in files) {
    final source = sources[file]!;
    if (file.endsWith('.dart')) {
      if (nativeTargets.contains(file)) {
        throw FormatException(
          'Dart file cannot be both a Dart and native target: $file',
        );
      }
      final edits = DartSpans(
        file,
        source,
        config,
        unmatchedKeep,
        unmatchedRewrite,
      ).collect();
      dart[file] = edits;
      spans.addAll(
        edits
            .where((edit) => edit.kind == EditKind.converted)
            .map((edit) => edit.before),
      );
    } else if (config.nativeFiles.contains(file)) {
      final matches = nativeSpans(source).toList();
      native[file] = matches;
      spans.addAll(matches.map((match) => match[0]!));
    }
  }
  if (unmatchedRewrite.isNotEmpty) {
    throw FormatException(
      unmatchedRewrite
          .map((key) => 'Unmatched rewrite: ${key.$1}: ${key.$2}')
          .join('\n'),
    );
  }
  warnings.addAll(
    unmatchedKeep.map((key) => 'Unmatched keep: ${key.$1}: ${key.$2}'),
  );

  final openCc = await openCcBatch(spans, config.openCcConfig);
  final glossed = <String, String>{};
  String translate(String span) =>
      glossed.putIfAbsent(span, () => config.glossary.apply(openCc[span]!));
  final results = <String, FileConversion>{};
  final allEdits = <Edit>[];
  for (final file in files) {
    final source = sources[file]!;
    final dartEdits = dart[file];
    if (dartEdits != null) {
      final edits = dartEdits.map((edit) {
        if (edit.kind != EditKind.converted) return edit;
        if (edit.before.replaceAll(_nonAscii, '') !=
            openCc[edit.before]!.replaceAll(_nonAscii, '')) {
          throw StateError(
            '$file:${edit.line}: OpenCC changed the ASCII skeleton',
          );
        }
        return Edit(
          file,
          edit.line,
          edit.kind,
          edit.offset,
          edit.end,
          edit.before,
          translate(edit.before),
        );
      }).toList();
      final result = FileConversion(source, edits);
      if (result.changed) parseDart('$file (converted)', result.converted);
      results[file] = result;
      allEdits.addAll(edits);
    } else {
      final edits = [
        for (final span in native[file] ?? const <Match>[])
          TextChange(span.start, span.end, span[0]!, translate(span[0]!)),
        if (file == iosInfoPlist)
          ?plistInsertion(source, config.iosInfoPlistAdd),
      ]..sort((a, b) => a.offset.compareTo(b.offset));
      results[file] = FileConversion(source, edits);
    }
  }
  return ConversionResult(results, allEdits, warnings);
}

/// Reads configured files and runs all checks before any optional writes.
Future<ConversionResult> convertRepo(
  String root,
  Config config, {
  bool write = false,
}) async {
  final canonicalRoot = await Directory(root).resolveSymbolicLinks();
  final paths = <String>{};
  final warnings = <String>[];
  for (final path in config.dartDirs) {
    final directory = Directory(p.join(canonicalRoot, repoPath(path, 'dart')));
    if (!await directory.exists()) {
      warnings.add('Missing Dart directory: $path');
      continue;
    }
    await _checkInRoot(canonicalRoot, directory);
    await for (final file in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (file is File && p.extension(file.path) == '.dart') {
        paths.add(
          p.split(p.relative(file.path, from: canonicalRoot)).join('/'),
        );
      }
    }
  }
  for (final path in {
    ...config.nativeFiles,
    if (config.iosInfoPlistAdd.isNotEmpty) iosInfoPlist,
  }) {
    final file = File(p.join(canonicalRoot, repoPath(path, 'native')));
    if (await file.exists()) paths.add(path);
  }
  final sorted = paths.toList()..sort();
  final sources = <String, String>{};
  for (final path in sorted) {
    final file = File(p.join(canonicalRoot, path));
    await _checkInRoot(canonicalRoot, file);
    final bytes = await file.readAsBytes();
    final hasBom =
        bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf;
    sources[path] = '${hasBom ? '\uFEFF' : ''}${utf8.decode(bytes)}';
  }

  final result = await convertSources(sources, config);
  if (write) {
    for (final entry in result.files.entries) {
      if (entry.value.changed) {
        await File(
          p.join(canonicalRoot, entry.key),
        ).writeAsString(entry.value.converted);
      }
    }
  }
  return ConversionResult(result.files, result.edits, [
    ...warnings,
    ...result.warnings,
  ]);
}

Future<void> _checkInRoot(String root, FileSystemEntity entity) async {
  if (!p.isWithin(root, await entity.resolveSymbolicLinks())) {
    throw FileSystemException(
      'Conversion target resolves outside the repo',
      entity.path,
    );
  }
}
