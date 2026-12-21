import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Stores optional product images strictly on the local device.
///
/// Images are saved under `<appDocumentsDir>/product_images/<productId>.jpg`
/// and are never synced to the server.
class ProductImageService {
  ProductImageService._();

  static const String _dirName = 'product_images';

  static Future<Directory> _getImagesDir() async {
    final appDir = await getApplicationDocumentsDirectory();
    final imagesDir = Directory(p.join(appDir.path, _dirName));
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }
    return imagesDir;
  }

  static Future<File> _fileFor(String productId) async {
    final dir = await _getImagesDir();
    return File(p.join(dir.path, '$productId.jpg'));
  }

  /// Returns the local image [File] for [productId], or `null` if none exists.
  static Future<File?> getImageFile(String productId) async {
    final file = await _fileFor(productId);
    if (await file.exists()) {
      return file;
    }
    return null;
  }

  /// Copies [sourceFile] into the local product images folder for [productId].
  static Future<File> saveImage(String productId, File sourceFile) async {
    final target = await _fileFor(productId);
    return sourceFile.copy(target.path);
  }

  /// Deletes the local image for [productId] if it exists.
  static Future<void> deleteImage(String productId) async {
    final file = await _fileFor(productId);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
