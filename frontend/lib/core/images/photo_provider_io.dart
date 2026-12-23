import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';

ImageProvider photoProvider(String url) => DiskCachedPhoto(url);

/// A network photo saved in the app's cache folder after its first download.
///
/// Flutter's own [NetworkImage] only caches in memory, so every launch
/// downloaded the same photos again. The folder needs no size limit: only the
/// bundled destination catalogue uses it, and the system may empty it.
/// Any disk problem falls back to the network.
@immutable
class DiskCachedPhoto extends ImageProvider<DiskCachedPhoto> {
  const DiskCachedPhoto(this.url);

  final String url;

  static final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);

  /// Folder override for tests.
  @visibleForTesting
  static Directory? debugFolder;

  /// Download override for tests.
  @visibleForTesting
  static Future<Uint8List> Function(String url)? debugDownload;

  @override
  Future<DiskCachedPhoto> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<DiskCachedPhoto>(this);

  @override
  ImageStreamCompleter loadImage(
    DiskCachedPhoto key,
    ImageDecoderCallback decode,
  ) =>
      MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1,
        debugLabel: url,
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    File? file;
    try {
      file = await _file();
      final bytes = await readBytes(file);
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      // Never keep a damaged file or a failed load: a later attempt retries.
      unawaited(_delete(file));
      scheduleMicrotask(
        () => PaintingBinding.instance.imageCache.evict(this),
      );
      rethrow;
    }
  }

  Future<File?> _file() async {
    try {
      final folder = debugFolder ??
          Directory(
            '${(await getApplicationCacheDirectory()).path}/destination_photos',
          );
      return File('${folder.path}/${sha256.convert(utf8.encode(url))}');
    } catch (_) {
      return null;
    }
  }

  /// The photo's bytes, from [file] when present, else downloaded and saved.
  @visibleForTesting
  Future<Uint8List> readBytes(File? file) async {
    if (file != null) {
      try {
        if (await file.exists()) return await file.readAsBytes();
      } catch (_) {
        // Unreadable: download instead.
      }
    }

    final bytes = await (debugDownload ?? _download)(url);
    if (file != null) unawaited(_save(file, bytes));
    return bytes;
  }

  static Future<Uint8List> _download(String url) async {
    final uri = Uri.parse(url);
    final response = await (await _http.getUrl(uri)).close();
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw NetworkImageLoadException(
        statusCode: response.statusCode,
        uri: uri,
      );
    }
    return consolidateHttpClientResponseBytes(response);
  }

  static int _saves = 0;

  static Future<void> _save(File file, Uint8List bytes) async {
    // Written aside and renamed, so a half-written photo is never read.
    final part = File('${file.path}.${_saves++}.part');
    try {
      await file.parent.create(recursive: true);
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
    } catch (_) {
      // The photo is shown anyway; it is only not kept.
      await _delete(part);
    }
  }

  static Future<void> _delete(File? file) async {
    try {
      if (file != null && await file.exists()) await file.delete();
    } catch (_) {}
  }

  @override
  bool operator ==(Object other) =>
      other is DiskCachedPhoto && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => 'DiskCachedPhoto("$url")';
}
