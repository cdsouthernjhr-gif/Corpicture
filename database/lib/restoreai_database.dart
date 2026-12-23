import 'package:flutter/services.dart';

/// The same files the Windows engine runs, in order. A test checks that none is missing here.
const migrationFiles = [
  '0001_foundation.sql',
  '0002_video.sql',
  '0003_portable_projects.sql',
  '0004_device_bridge.sql',
  '0005_cloud.sql',
];

/// The single statements of every schema version. Comments are removed.
Future<List<List<String>>> loadMigrations([AssetBundle? bundle]) async => [
  for (final f in migrationFiles)
    splitStatements(await (bundle ?? rootBundle).loadString('packages/restoreai_database/migrations/$f')),
];

List<String> splitStatements(String sql) => sql
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('--'))
    .join('\n')
    .split(';')
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList();
