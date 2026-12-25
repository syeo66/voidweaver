import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/subsonic_api.dart';
import 'album_tile.dart';

/// A grid of [AlbumGridTile]s. It has as many columns as it takes for a tile
/// to be at most [maxTileWidth] wide, and for a whole one to fit the grid's
/// height: a phone in landscape has little of it, and tiles sized by the
/// width alone would be cut off, title and all.
class AlbumGrid extends StatelessWidget {
  static const maxTileWidth = 200.0;

  /// Tiles aren't made narrower for a low grid; it scrolls instead
  static const minTileWidth = 96.0;

  final List<Album> albums;

  /// See [AlbumGridTile.showArtist]
  final bool showArtist;
  final ScrollController? controller;

  /// Around the grid, and between its tiles
  final double padding;

  const AlbumGrid({
    super.key,
    required this.albums,
    this.showArtist = true,
    this.controller,
    this.padding = 8,
  });

  @override
  Widget build(BuildContext context) {
    final textHeight = AlbumGridTile.textHeight(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // A tile is as much taller than wide as its text, so the cover is
        // square
        final widest = (constraints.maxHeight - 2 * padding - textHeight).clamp(
          minTileWidth,
          maxTileWidth,
        );
        final width = constraints.maxWidth - 2 * padding;
        final columns = math.max(
          1,
          ((width + padding) / (widest + padding)).ceil(),
        );
        final tileWidth = (width - padding * (columns - 1)) / columns;
        return GridView.builder(
          controller: controller,
          padding: EdgeInsets.all(padding),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: padding,
            crossAxisSpacing: padding,
            mainAxisExtent: tileWidth + textHeight,
          ),
          itemCount: albums.length,
          itemBuilder: (context, index) =>
              AlbumGridTile(album: albums[index], showArtist: showArtist),
        );
      },
    );
  }
}
