import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:material_ui/material_ui.dart';

import 'subsonic_api.dart';

/// Loads cover art with consistent caching: every image goes through here, so
/// the cache key ([SubsonicApi.coverArtCacheKey]) is the same everywhere. The
/// disk cache belongs to the login ([SubsonicApi.coverArtCache]).
class ImageCacheManager {
  /// Sizes cover art is requested at, in pixels. Each image is fetched at the
  /// smallest of these that covers its box in physical pixels, so the server
  /// and the cache keep a few sizes of a cover rather than one per box.
  static const coverArtSizes = [150, 300, 600, 1200];

  // For a box that's unbounded in both directions
  static const _defaultCoverArtSize = 600;

  /// The size in [coverArtSizes] for a box whose longer side is [extent]
  /// logical pixels (null if unbounded).
  @visibleForTesting
  static int coverArtSizeFor(double? extent, double pixelRatio) {
    if (extent == null || !extent.isFinite) return _defaultCoverArtSize;
    final pixels = extent * pixelRatio;
    return coverArtSizes.firstWhere(
      (size) => size >= pixels,
      orElse: () => coverArtSizes.last,
    );
  }

  /// The longer finite side of a box [width] x [height] within
  /// [constraints], or null if both are unbounded
  static double? _extentOf(
    BoxConstraints constraints,
    double? width,
    double? height,
  ) {
    final sides = [
      width ?? constraints.maxWidth,
      height ?? constraints.maxHeight,
    ].where((side) => side.isFinite);
    return sides.isEmpty ? null : sides.reduce(math.max);
  }

  /// Cover art [coverArtId] of [api]'s server, fetched at a size that fits
  /// its box (see [coverArtSizes]) and decoded at the size in physical pixels
  /// when [width] and [height] are given
  static Widget buildCoverArt({
    required SubsonicApi api,
    required String coverArtId,
    Key? key,
    double? width,
    double? height,
    BoxFit? fit,
    Widget Function(BuildContext, String)? placeholder,
    Widget Function(BuildContext, String, dynamic)? errorWidget,
  }) {
    Widget image(BuildContext context, double? extent) {
      final pixelRatio = MediaQuery.devicePixelRatioOf(context);
      final size = coverArtSizeFor(extent, pixelRatio);
      return CoverArtImage(
        url: api.getCoverArtUrl(coverArtId, size: size),
        cacheKey: api.coverArtCacheKey(coverArtId, size: size),
        cacheManager: api.coverArtCache,
        width: width,
        height: height,
        fit: fit ?? BoxFit.cover,
        placeholder:
            placeholder ?? (context, url) => _buildPlaceholder(context),
        errorWidget:
            errorWidget ??
            (context, url, error) => _buildErrorWidget(context, url, error),
        memCacheWidth: width == null ? null : (width * pixelRatio).round(),
        memCacheHeight: height == null ? null : (height * pixelRatio).round(),
      );
    }

    if (width != null && height != null) {
      return Builder(
        key: key,
        builder: (context) => image(context, math.max(width, height)),
      );
    }
    // The box's size comes from the parent
    return LayoutBuilder(
      key: key,
      builder: (context, constraints) =>
          image(context, _extentOf(constraints, width, height)),
    );
  }

  /// Cover art as an [ImageProvider], e.g. for a [CircleAvatar], fetched at
  /// [size] pixels (one of [coverArtSizes]) and decoded at that size
  static ImageProvider coverArtProvider(
    SubsonicApi api,
    String coverArtId, {
    int size = 150,
  }) {
    return CoverArtImageProvider(
      api.getCoverArtUrl(coverArtId, size: size),
      cacheKey: api.coverArtCacheKey(coverArtId, size: size),
      cacheManager: api.coverArtCache,
      decodeWidth: size,
      decodeHeight: size,
    );
  }

  /// Square album art with rounded corners
  static Widget buildAlbumArt({
    required SubsonicApi api,
    required String coverArtId,
    double size = 60,
  }) {
    return Builder(
      builder: (context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: buildCoverArt(
            api: api,
            coverArtId: coverArtId,
            width: size,
            height: size,
            fit: BoxFit.cover,
          ),
        ),
      ),
    );
  }

  /// Default placeholder widget
  static Widget _buildPlaceholder(BuildContext context) {
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Center(
        child: CircularProgressIndicator(
          strokeWidth: 2,
          valueColor: AlwaysStoppedAnimation<Color>(
            Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// Default error widget
  static Widget _buildErrorWidget(
    BuildContext context,
    String url,
    dynamic error,
  ) {
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Icon(
        Icons.music_note,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        size: 24,
      ),
    );
  }

  /// Clears the cover art of [api]'s login from disk, and all images from
  /// memory
  static Future<void> clearCache(SubsonicApi api) async {
    await api.coverArtCache.emptyCache();
    // Covers cached by versions that used the default manager
    await DefaultCacheManager().emptyCache();
    PaintingBinding.instance.imageCache.clear();
  }
}

/// A cover image fetched through the login's [CacheManager] (the same disk
/// cache [CoverArtFileService] writes), shown with a placeholder while it
/// loads, an error widget when it fails, and faded in once decoded. Decoded
/// at [memCacheWidth] x [memCacheHeight] physical pixels at most.
class CoverArtImage extends StatefulWidget {
  const CoverArtImage({
    required this.url,
    required this.cacheKey,
    required this.cacheManager,
    this.width,
    this.height,
    this.fit,
    this.placeholder,
    this.errorWidget,
    this.memCacheWidth,
    this.memCacheHeight,
    this.fadeInDuration = const Duration(milliseconds: 200),
    super.key,
  });

  final String url;
  final String cacheKey;
  final CacheManager cacheManager;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final Widget Function(BuildContext, String)? placeholder;
  final Widget Function(BuildContext, String, dynamic)? errorWidget;
  final int? memCacheWidth;
  final int? memCacheHeight;
  final Duration fadeInDuration;

  @override
  State<CoverArtImage> createState() => _CoverArtImageState();
}

class _CoverArtImageState extends State<CoverArtImage> {
  @override
  Widget build(BuildContext context) {
    // Through an ImageProvider, so a cover Flutter's image cache already holds
    // is there on the first frame, without a flash of the placeholder
    return Image(
      image: CoverArtImageProvider(
        widget.url,
        cacheKey: widget.cacheKey,
        cacheManager: widget.cacheManager,
        decodeWidth: widget.memCacheWidth,
        decodeHeight: widget.memCacheHeight,
      ),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        if (frame == null) {
          final placeholder = widget.placeholder;
          return placeholder != null
              ? placeholder(context, widget.url)
              : ImageCacheManager._buildPlaceholder(context);
        }
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: widget.fadeInDuration,
          builder: (context, opacity, child) =>
              Opacity(opacity: opacity, child: child),
          child: child,
        );
      },
      errorBuilder: (context, error, stackTrace) {
        final errorWidget = widget.errorWidget;
        return errorWidget != null
            ? errorWidget(context, widget.url, error)
            : ImageCacheManager._buildErrorWidget(context, widget.url, error);
      },
    );
  }
}

/// The image provider behind [CoverArtImage] and
/// [ImageCacheManager.coverArtProvider]: fetches the file through the login's
/// [CacheManager] and decodes it at [decodeWidth] x [decodeHeight] pixels at
/// most (the file's own size where null).
class CoverArtImageProvider extends ImageProvider<CoverArtImageProvider> {
  CoverArtImageProvider(
    this.url, {
    required this.cacheKey,
    required this.cacheManager,
    this.decodeWidth,
    this.decodeHeight,
  });

  /// Where the cover is fetched from. Not part of the provider's identity: a
  /// URL carries a fresh auth token every time, so [cacheKey] stands for it.
  final String url;
  final String cacheKey;
  final CacheManager cacheManager;
  final int? decodeWidth;
  final int? decodeHeight;

  @override
  Future<CoverArtImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<CoverArtImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CoverArtImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadOrEvict(key, decode),
      scale: 1.0,
      debugLabel: key.cacheKey,
    );
  }

  /// Loads the cover; one that fails leaves Flutter's image cache, which
  /// otherwise keeps the failure, so the cover would stay broken wherever
  /// it's shown next, also once the network or the password is fine again.
  Future<ui.Codec> _loadOrEvict(
    CoverArtImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    try {
      return await _load(key, decode);
    } catch (_) {
      // Not right away: the image cache may only be about to add the key
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  Future<ui.Codec> _load(
    CoverArtImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final file = await key.cacheManager.getSingleFile(
      key.url,
      key: key.cacheKey,
    );
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      await file.readAsBytes(),
    );
    return decode(
      buffer,
      getTargetSize: (intrinsicWidth, intrinsicHeight) => ui.TargetImageSize(
        width: _limited(key.decodeWidth, intrinsicWidth),
        height: _limited(key.decodeHeight, intrinsicHeight),
      ),
    );
  }

  /// [target], but never more than the image's own [intrinsic] pixels
  static int? _limited(int? target, int intrinsic) =>
      target == null ? null : math.min(target, intrinsic);

  @override
  bool operator ==(Object other) =>
      other is CoverArtImageProvider &&
      other.cacheKey == cacheKey &&
      other.decodeWidth == decodeWidth &&
      other.decodeHeight == decodeHeight &&
      identical(other.cacheManager, cacheManager);

  @override
  int get hashCode => Object.hash(
    cacheKey,
    decodeWidth,
    decodeHeight,
    identityHashCode(cacheManager),
  );

  @override
  String toString() =>
      'CoverArtImageProvider("$cacheKey", ${decodeWidth}x$decodeHeight px)';
}
