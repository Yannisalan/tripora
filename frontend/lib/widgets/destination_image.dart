import 'package:flutter/material.dart';

import '../core/design/glass/glass_tokens.dart';
import '../core/images/photo_provider.dart';
import '../core/theme/app_theme.dart';

/// Network destination photo with one consistent loading behaviour:
///
/// - the dark placeholder shows until the first frame is decoded,
/// - the photo then fades in briefly (instant under reduced motion, and
///   instant for images already in the cache),
/// - a failed load keeps a calm placeholder with an icon instead of an
///   error.
///
/// The photo is downloaded and decoded for the size it is shown at, never
/// wider than [cacheWidth], so long lists stay light on mobile data and never
/// exhaust WebGL texture memory on iOS Safari. Downloads are kept on the
/// device (see [photoProvider]).
///
/// Nothing is downloaded while the photo is in a tab that has not been
/// opened yet: the shell keeps all five tabs mounted from the start.
class DestinationImage extends StatefulWidget {
  const DestinationImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.cacheWidth = 960,
    this.placeholder,
    this.showErrorIcon = true,
  });

  final String url;
  final BoxFit fit;
  final Alignment alignment;

  /// Upper limit for the decoded width, in physical pixels.
  final int cacheWidth;

  /// Shown while loading and on error. Defaults to the dark surface.
  final Widget? placeholder;

  final bool showErrorIcon;

  @override
  State<DestinationImage> createState() => _DestinationImageState();

  static const Duration _fade = Duration(milliseconds: 280);

  /// Decode widths. Coarse steps, so resizing a window does not decode the
  /// same photo again for every pixel.
  static const List<int> _widths = [250, 500, 750, 960];

  /// Smallest decode width that fills [box] at [pixelRatio].
  @visibleForTesting
  static int decodeWidthFor(Size box, double pixelRatio, int limit) {
    // A tall box is filled by the photo's height; catalogue photos are about
    // 3:2, so that needs 1.5 times the box height in width.
    final needed = (box.width.isFinite ? box.width : 0.0)
            .clamp((box.height.isFinite ? box.height : 0.0) * 1.5,
                double.infinity) *
        pixelRatio;
    if (needed <= 0) return limit;
    for (final width in _widths) {
      if (width >= needed) return width < limit ? width : limit;
    }
    return limit;
  }

  /// Wikimedia's own 500 px rendition of a 960 px catalogue photo (about a
  /// third of the bytes) when that is enough, else [url] itself.
  @visibleForTesting
  static String sourceFor(String url, int decodeWidth) =>
      decodeWidth <= 500 &&
              url.startsWith('https://upload.wikimedia.org/') &&
              url.contains('/960px-')
          ? url.replaceFirst('/960px-', '/500px-')
          : url;
}

class _DestinationImageState extends State<DestinationImage> {
  /// Stays true once the photo has been on a visible tab, so switching tabs
  /// never reloads it.
  bool _wanted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _wanted = _wanted || Visibility.of(context);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.triporaColors;
    final base = widget.placeholder ?? ColoredBox(color: colors.surfaceSecondary);

    if (!_wanted) return base;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = DestinationImage.decodeWidthFor(
          constraints.biggest,
          MediaQuery.devicePixelRatioOf(context),
          widget.cacheWidth,
        );
        final source = DestinationImage.sourceFor(widget.url, width);
        return _photo(
          context,
          source,
          width,
          base,
          // A missing smaller rendition falls back to the original photo.
          onError: source == widget.url
              ? null
              : () => _photo(context, widget.url, width, base),
        );
      },
    );
  }

  Widget _photo(
    BuildContext context,
    String source,
    int decodeWidth,
    Widget base, {
    Widget Function()? onError,
  }) {
    final colors = context.triporaColors;

    return Image(
      image: ResizeImage.resizeIfNeeded(
        decodeWidth,
        null,
        photoProvider(source),
      ),
      fit: widget.fit,
      alignment: widget.alignment,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return Stack(
          fit: StackFit.expand,
          children: [
            base,
            AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: GlassMotion.resolve(context, DestinationImage._fade),
              curve: Curves.easeOut,
              child: child,
            ),
          ],
        );
      },
      errorBuilder: (context, error, stackTrace) {
        if (onError != null) return onError();
        if (!widget.showErrorIcon) return base;
        return Stack(
          fit: StackFit.expand,
          children: [
            base,
            Center(
              child: Icon(
                Icons.image_not_supported_outlined,
                size: 32,
                color: colors.textMuted,
              ),
            ),
          ],
        );
      },
    );
  }
}
