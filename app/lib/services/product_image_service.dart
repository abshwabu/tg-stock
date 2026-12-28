import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Stores optional product images strictly on the local device.
///
/// Images are resized, EXIF-oriented, and compressed as JPEG under
/// `<appDocumentsDir>/product_images/<productId>.jpg` and are never synced
/// to the server.
class ProductImageService {
  ProductImageService._();

  static const String _dirName = 'product_images';
  static const int _maxDimension = 600;
  static const int _jpegQuality = 75;

  /// Optional base directory override for tests (avoids path_provider channel).
  static Directory? baseDirOverride;

  static Future<Directory> _getImagesDir() async {
    final appDir = baseDirOverride ?? await getApplicationDocumentsDirectory();
    final imagesDir = Directory(p.join(appDir.path, _dirName));
    if (!imagesDir.existsSync()) {
      imagesDir.createSync(recursive: true);
    }
    return imagesDir;
  }

  static Future<File> _fileFor(String productId) async {
    final dir = await _getImagesDir();
    return File(p.join(dir.path, '$productId.jpg'));
  }

  /// Returns the local image [File] for [productId], or `null` if none exists.
  static Future<File?> getImageFile(String productId) async {
    try {
      final file = await _fileFor(productId);
      if (file.existsSync()) {
        return file;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Batch-resolves existing local image [File]s for [productIds] in a single directory lookup.
  static Future<Map<String, File>> getImageFiles(Iterable<String> productIds) async {
    final result = <String, File>{};
    try {
      final dir = await _getImagesDir();
      for (final id in productIds) {
        final file = File(p.join(dir.path, '$id.jpg'));
        if (file.existsSync()) {
          result[id] = file;
        }
      }
    } catch (_) {
      // Ignore storage errors and fall back to placeholders
    }
    return result;
  }

  /// Compresses and saves [sourceFile] as an optimized JPEG for [productId].
  static Future<File> saveImage(String productId, File sourceFile) async {
    final target = await _fileFor(productId);
    final bytes = await sourceFile.readAsBytes();
    final decoded = img.decodeImage(bytes);

    if (decoded == null) {
      return sourceFile.copy(target.path);
    }

    var processed = img.bakeOrientation(decoded);
    if (processed.width > _maxDimension || processed.height > _maxDimension) {
      processed = processed.width >= processed.height
          ? img.copyResize(processed, width: _maxDimension)
          : img.copyResize(processed, height: _maxDimension);
    }

    final jpegBytes = img.encodeJpg(processed, quality: _jpegQuality);
    return target.writeAsBytes(jpegBytes, flush: true);
  }

  /// Deletes the local image for [productId] if it exists.
  static Future<void> deleteImage(String productId) async {
    final file = await _fileFor(productId);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
