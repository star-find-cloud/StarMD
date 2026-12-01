import 'package:flutter/services.dart';

class BundledDocument {
  const BundledDocument(this.assetPath, this.source);

  final String assetPath;
  final String source;

  String get fileName => assetPath.split('/').last;
}

Future<List<BundledDocument>> loadBundledDocuments(AssetBundle bundle) async {
  final manifest = await AssetManifest.loadFromAssetBundle(bundle);
  final paths =
      manifest
          .listAssets()
          .where(
            (path) =>
                path.startsWith('assets/documents/') &&
                path.toLowerCase().endsWith('.md'),
          )
          .toList()
        ..sort();
  return Future.wait([
    for (final path in paths)
      bundle
          .loadString(path, cache: false)
          .then((source) => BundledDocument(path, source)),
  ]);
}
