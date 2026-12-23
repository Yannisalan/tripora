import 'package:flutter/painting.dart';

import 'photo_provider_web.dart'
    if (dart.library.io) 'photo_provider_io.dart' as platform;

/// Loads a public catalogue photo, kept on the device between launches: in
/// the browser's HTTP cache on the web, in the app's cache folder elsewhere.
///
/// Only for public pictures. Nothing user-specific may be loaded with it.
ImageProvider photoProvider(String url) => platform.photoProvider(url);
