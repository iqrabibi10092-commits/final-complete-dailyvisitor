import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Theme;
import 'package:flutter_map/flutter_map.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_tile_renderer/vector_tile_renderer.dart'
    show ProvidedThemes, Theme, ThemeLayerType;

import '../services/offline_map_service.dart';

/// 1x1 transparent PNG used whenever a tile is already satisfied by the local
/// Punjab vector MBTiles layer or when offline outside local coverage.
final Uint8List kTransparentTilePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

Theme? _cachedOfflineVectorTheme;

Theme getOfflineVectorTheme() {
  return _cachedOfflineVectorTheme ??= ProvidedThemes.lightTheme().copyWith(
    types: {
      ThemeLayerType.background,
      ThemeLayerType.fill,
      ThemeLayerType.fillExtrusion,
      ThemeLayerType.line,
      ThemeLayerType.symbol,
    },
  );
}

/// Custom online TileProvider that:
/// 1. Never fires network requests for tiles already present in local Punjab MBTiles.
/// 2. Avoids hammering failed online requests via a short network cooldown when offline.
/// 3. Falls back seamlessly to permitted online OpenStreetMap tiles outside Punjab when connected.
class SmartOnlineOsmTileProvider extends NetworkTileProvider {
  final OfflineMapService offlineMapService;
  final Duration offlineCooldown;
  DateTime? _lastNetworkFailureAt;

  SmartOnlineOsmTileProvider({
    OfflineMapService? offlineMapService,
    this.offlineCooldown = const Duration(seconds: 15),
    super.headers,
  }) : offlineMapService = offlineMapService ?? OfflineMapService.instance;

  bool get isInOfflineCooldown {
    final last = _lastNetworkFailureAt;
    if (last == null) return false;
    return DateTime.now().difference(last) < offlineCooldown;
  }

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    return _resolveTileImage(
      coordinates,
      () => super.getImage(coordinates, options),
    );
  }

  @override
  ImageProvider getImageWithCancelLoadingSupport(
    TileCoordinates coordinates,
    TileLayer options,
    Future<void> cancelLoading,
  ) {
    return _resolveTileImage(
      coordinates,
      () => super.getImageWithCancelLoadingSupport(
        coordinates,
        options,
        cancelLoading,
      ),
    );
  }

  ImageProvider _resolveTileImage(
    TileCoordinates coordinates,
    ImageProvider Function() networkImageBuilder,
  ) {
    if (offlineMapService.coversTile(
      coordinates.z,
      coordinates.x,
      coordinates.y,
    )) {
      offlineMapService.notifyOutsideOfflineCoverage(false);
      return MemoryImage(kTransparentTilePng);
    }

    if (isInOfflineCooldown) {
      offlineMapService.notifyOutsideOfflineCoverage(true);
      return MemoryImage(kTransparentTilePng);
    }

    return _CooldownAwareTileImageProvider(
      inner: networkImageBuilder(),
      onNetworkSuccess: () {
        _lastNetworkFailureAt = null;
        offlineMapService.notifyOutsideOfflineCoverage(false);
      },
      onNetworkFailure: () {
        _lastNetworkFailureAt = DateTime.now();
        offlineMapService.notifyOutsideOfflineCoverage(true);
      },
    );
  }
}

class _CooldownAwareTileImageProvider
    extends ImageProvider<_CooldownAwareTileImageProvider> {
  final ImageProvider inner;
  final VoidCallback onNetworkSuccess;
  final VoidCallback onNetworkFailure;

  const _CooldownAwareTileImageProvider({
    required this.inner,
    required this.onNetworkSuccess,
    required this.onNetworkFailure,
  });

  @override
  Future<_CooldownAwareTileImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<_CooldownAwareTileImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _CooldownAwareTileImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return OneFrameImageStreamCompleter(
      _loadInnerImage(),
    );
  }

  Future<ImageInfo> _loadInnerImage() async {
    final c = Completer<ImageInfo>();
    final stream = inner.resolve(ImageConfiguration.empty);
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (image, synchronousCall) {
        onNetworkSuccess();
        stream.removeListener(listener);
        if (!c.isCompleted) c.complete(image);
      },
      onError: (exception, stackTrace) {
        onNetworkFailure();
        stream.removeListener(listener);
        if (!c.isCompleted) c.completeError(exception, stackTrace);
      },
    );
    stream.addListener(listener);
    return c.future;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _CooldownAwareTileImageProvider && other.inner == inner;
  }

  @override
  int get hashCode => inner.hashCode;
}

/// Drop-in replacement widget for existing `TileLayer` + `RichAttributionWidget`
/// children inside `FlutterMap`. Preserves existing online OpenStreetMap tiles
/// while prioritizing the bundled offline Punjab MBTiles vector dataset.
class OfflineAwareTileLayers extends StatefulWidget {
  final OfflineMapService? offlineMapService;
  final String onlineUrlTemplate;
  final String userAgentPackageName;
  final bool showAttribution;
  final bool showMissingAreaBanner;

  const OfflineAwareTileLayers({
    super.key,
    this.offlineMapService,
    this.onlineUrlTemplate = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    this.userAgentPackageName = 'com.dailyvisitor.app',
    this.showAttribution = true,
    this.showMissingAreaBanner = true,
  });

  @override
  State<OfflineAwareTileLayers> createState() => _OfflineAwareTileLayersState();
}

class _OfflineAwareTileLayersState extends State<OfflineAwareTileLayers> {
  late final OfflineMapService _service;
  late final SmartOnlineOsmTileProvider _onlineTileProvider;

  @override
  void initState() {
    super.initState();
    _service = widget.offlineMapService ?? OfflineMapService.instance;
    _onlineTileProvider = SmartOnlineOsmTileProvider(
      offlineMapService: _service,
    );
    unawaited(_service.ensureInitialized());
  }

  @override
  void dispose() {
    _onlineTileProvider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ValueListenableBuilder<OfflineMapStatus>(
        valueListenable: _service.statusNotifier,
        builder: (context, status, _) {
          final hasOfflineMap =
              status.state == OfflineMapInitState.ready &&
              _service.vectorTileProvider != null;

          return Stack(
            fit: StackFit.expand,
            children: [
              if (hasOfflineMap)
                VectorTileLayer(
                  theme: getOfflineVectorTheme(),
                  tileProviders: TileProviders({
                    'openmaptiles': _service.vectorTileProvider!,
                  }),
                  layerMode: VectorTileLayerMode.raster,
                  maximumTileSubstitutionDifference: 2,
                  concurrency: 2,
                ),
              TileLayer(
                urlTemplate: widget.onlineUrlTemplate,
                userAgentPackageName: widget.userAgentPackageName,
                tileProvider: _onlineTileProvider,
                errorTileCallback: (tile, error, stackTrace) {
                  if (!_service.coversTile(
                    tile.coordinates.z,
                    tile.coordinates.x,
                    tile.coordinates.y,
                  )) {
                    _service.notifyOutsideOfflineCoverage(true);
                  }
                },
                errorImage: MemoryImage(kTransparentTilePng),
              ),
              if (widget.showMissingAreaBanner && status.outsideOfflineCoverage)
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Text(
                        'Offline: Area outside bundled Punjab MBTiles — connect internet for rest of Pakistan',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              if (widget.showAttribution)
                RichAttributionWidget(
                  attributions: [
                    const TextSourceAttribution('© OpenStreetMap contributors'),
                    if (hasOfflineMap)
                      const TextSourceAttribution('© OpenMapTiles'),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Helper used for non-crashing transparent fallback image decoding
Future<ui.Codec> decodeTransparentTile(
  ui.ImmutableBuffer buffer, {
  ui.TargetImageSizeCallback? getTargetSize,
}) async {
  return ui.instantiateImageCodecWithSize(buffer);
}
