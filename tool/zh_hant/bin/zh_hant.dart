import 'dart:io';

import 'package:soundcore_zh_hant/zh_hant.dart';

const _usage =
    'Usage: dart run bin/zh_hant.dart <report|apply> --root <path> [--force]';

Future<void> main(List<String> args) async {
  try {
    final (command, root, force) = _arguments(args);
    final apply = command == 'apply';
    if (apply && !force && Platform.environment['CI'] != 'true') {
      throw StateError(
        'Refusing to apply outside CI; use --force only in a throwaway checkout.',
      );
    }
    final result = await convertRepo(root, Config.load(root), write: apply);
    if (!apply) {
      for (final edit in result.edits) {
        stdout.writeln(
          '${edit.file}:${edit.line}: '
          '${_oneLine(edit.before)} → ${_oneLine(edit.after)} [${edit.kind.label}]',
        );
      }
    }
    for (final warning in result.warnings) {
      stderr.writeln('Warning: $warning');
    }
    final filesChanged = result.files.values
        .where((file) => file.changed)
        .length;
    final counts = <EditKind, int>{};
    var changedByConversion = 0;
    var skipped = 0;
    for (final edit in result.edits) {
      counts.update(edit.kind, (n) => n + 1, ifAbsent: () => 1);
      if (edit.kind == EditKind.converted && edit.changed)
        changedByConversion++;
      if (edit.kind.skipped) skipped++;
    }
    int count(EditKind kind) => counts[kind] ?? 0;
    final skippedKinds = EditKind.values
        .where((kind) => kind.skipped)
        .map((kind) => '${kind.label.substring(8)} ${count(kind)}')
        .join(', ');
    stdout.writeln(
      '${apply ? 'Apply' : 'Report (dry run)'}: '
      '$filesChanged/${result.files.length} files changed; '
      'literals: ${count(EditKind.converted)} converted ($changedByConversion changed), '
      '${count(EditKind.kept)} kept, ${count(EditKind.rewritten)} rewritten, '
      '$skipped skipped ($skippedKinds); ${result.warnings.length} warnings.',
    );
  } on FormatException catch (error) {
    stderr.writeln('Error: ${error.message}');
    exitCode = 1;
  } on Exception catch (error) {
    stderr.writeln('Error: $error');
    exitCode = 1;
  } on StateError catch (error) {
    stderr.writeln('Error: ${error.message}');
    exitCode = 1;
  }
}

String _oneLine(String text) =>
    text.replaceAll('\r', r'\r').replaceAll('\n', r'\n');

(String, String, bool) _arguments(List<String> args) {
  if (args.isEmpty || !['report', 'apply'].contains(args.first)) {
    throw const FormatException(_usage);
  }
  String? root;
  var force = false;
  for (var i = 1; i < args.length; i++) {
    if (args[i] == '--root' &&
        root == null &&
        i + 1 < args.length &&
        args[i + 1].isNotEmpty &&
        !args[i + 1].startsWith('--')) {
      root = args[++i];
    } else if (args[i] == '--force' && !force && args.first == 'apply') {
      force = true;
    } else {
      throw const FormatException(_usage);
    }
  }
  if (root == null) throw const FormatException(_usage);
  return (args.first, root, force);
}
