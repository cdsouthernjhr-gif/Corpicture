import 'dart:convert';

import 'package:flutter/services.dart';

const modelAssets = 'packages/restoreai_models/';

/// The models that were tested for Android, from the list that Windows uses too.
Future<List<Map<String, dynamic>>> loadAndroidModels([AssetBundle? bundle]) async =>
    androidModels(await (bundle ?? rootBundle).loadString('${modelAssets}manifest.json'));

List<Map<String, dynamic>> androidModels(String manifest) => [
  for (final m in ((jsonDecode(manifest) as Map)['models'] as List).cast<Map<String, dynamic>>())
    if (m['android'] != null) m,
];
