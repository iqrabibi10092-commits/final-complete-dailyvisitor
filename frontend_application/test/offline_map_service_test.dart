import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/services/offline_map_service.dart';
import 'package:frontend_application/widgets/offline_aware_tile_layers.dart';
import 'package:latlong2/latlong.dart';
import 'package:path/path.dart' as p;
import 'package:vector_map_tiles/vector_map_tiles.dart';

void main() {
  final realAssetPath = p.join(
    Directory.current.path,
    'assets',
    'map',
    'punjab_pakistan.mbtiles',
  );

  group('OfflineMapService & Real Punjab MBTiles Verification', () {
    late Directory tempSupportDir;

    setUp(() {
      tempSupportDir = Directory.systemTemp.createTempSync('offline_map_test_');
    });

    tearDown(() {
      if (tempSupportDir.existsSync()) {
        tempSupportDir.deleteSync(recursive: true);
      }
    });

    test(
      'first launch installs persistent MBTiles copy and restart reuses without recopying',
      () async {
        expect(File(realAssetPath).existsSync(), isTrue);

        int installCalls = 0;
        final service1 = OfflineMapService(
          supportDirResolver: () async => tempSupportDir,
          customAssetInstaller: (assetKey, targetPath) async {
            installCalls++;
            File(realAssetPath).copySync(targetPath);
            return true;
          },
        );

        final ok1 = await service1.ensureInitialized();
        expect(ok1, isTrue);
        expect(installCalls, 1);
        expect(service1.isReady, isTrue);

        final expectedDbPath = p.join(
          tempSupportDir.path,
          'offline_maps',
          'punjab_pakistan.mbtiles',
        );
        expect(File(expectedDbPath).existsSync(), isTrue);
        expect(service1.getTileCount(), 61524);
        expect(service1.minZoom, 0);
        expect(service1.maxZoom, 14);
        service1.dispose();

        // Simulate app restart with a fresh OfflineMapService instance pointing at same support dir
        final service2 = OfflineMapService(
          supportDirResolver: () async => tempSupportDir,
          customAssetInstaller: (assetKey, targetPath) async {
            installCalls++;
            return false;
          },
        );

        final ok2 = await service2.ensureInitialized();
        expect(ok2, isTrue);
        expect(installCalls, 1, reason: 'Restart must reuse persisted file');
        expect(service2.isReady, isTrue);
        service2.dispose();
      },
    );

    test(
      'verifies complete Punjab coverage across all named cities + rural districts and rejects outside coordinates',
      () async {
        final service = OfflineMapService();
        final ok = await service.ensureInitialized(
          overrideDatabasePath: realAssetPath,
        );
        expect(ok, isTrue);

        final punjabCities = <String, LatLng>{
          'Lahore': const LatLng(31.5204, 74.3587),
          'Rawalpindi': const LatLng(33.5651, 73.0169),
          'Faisalabad': const LatLng(31.4504, 73.1350),
          'Multan': const LatLng(30.1575, 71.5249),
          'Gujranwala': const LatLng(32.1877, 74.1945),
          'Sialkot': const LatLng(32.4945, 74.5229),
          'Bahawalpur': const LatLng(29.3956, 71.6836),
          'Sargodha': const LatLng(32.0740, 72.6861),
          'Sheikhupura': const LatLng(31.7167, 73.9850),
          'Jhelum': const LatLng(32.9425, 73.7257),
          'Gujrat': const LatLng(32.5731, 74.0750),
          'Rahim Yar Khan': const LatLng(28.4202, 70.2952),
          'Dera Ghazi Khan': const LatLng(30.0489, 70.6455),
          'Attock': const LatLng(33.7667, 72.3609),
          'Chakwal': const LatLng(32.9328, 72.8630),
          'Mianwali': const LatLng(32.5839, 71.5370),
          'Rural Layyah': const LatLng(30.9693, 70.9428),
          'Rural Bahawalnagar': const LatLng(29.9987, 73.2536),
          'Rural Rajanpur': const LatLng(29.1044, 70.3301),
          'Rural Bhakkar': const LatLng(31.6253, 71.0657),
        };

        for (final entry in punjabCities.entries) {
          expect(
            service.coversCoordinate(entry.value),
            isTrue,
            reason: '${entry.key} must be covered locally in Punjab MBTiles',
          );
        }

        // Overzoom z16 check in Lahore (covered locally via z14 ancestor)
        expect(service.coversTile(16, 46304, 26736), isTrue);

        // Karachi and London are strictly outside Punjab coverage
        expect(
          service.coversCoordinate(const LatLng(24.8607, 67.0011)),
          isFalse,
        );
        expect(
          service.coversCoordinate(const LatLng(51.5074, -0.1278)),
          isFalse,
        );

        // SmartOnlineOsmTileProvider returns local transparent overlay for Lahore z14
        final smartProvider = SmartOnlineOsmTileProvider(
          offlineMapService: service,
        );
        final tileLayer = TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.dailyvisitor.app',
          tileProvider: smartProvider,
        );
        final lahoreImg = smartProvider.getImageWithCancelLoadingSupport(
          const TileCoordinates(11576, 6679, 14),
          tileLayer,
          Future<void>.value(),
        );
        expect(lahoreImg, isA<MemoryImage>());
        smartProvider.dispose();
        service.dispose();
      },
    );

    test('handles insufficient storage or missing asset gracefully', () async {
      final service = OfflineMapService(
        supportDirResolver: () async => tempSupportDir,
        customAssetInstaller: (assetKey, targetPath) async {
          throw FileSystemException('No space left on device', targetPath);
        },
      );
      final ok = await service.ensureInitialized();
      expect(ok, isFalse);
      expect(service.isReady, isFalse);
      expect(service.statusNotifier.value.state, OfflineMapInitState.error);
      service.dispose();
    });

    testWidgets(
      'OfflineAwareTileLayers mounts VectorTileLayer + TileLayer when Punjab MBTiles is initialized',
      (tester) async {
        final service = OfflineMapService();
        final ok = await service.ensureInitialized(
          overrideDatabasePath: realAssetPath,
        );
        expect(ok, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FlutterMap(
                options: const MapOptions(
                  initialCenter: LatLng(31.5204, 74.3587),
                  initialZoom: 13.0,
                ),
                children: [
                  OfflineAwareTileLayers(offlineMapService: service),
                ],
              ),
            ),
          ),
        );

        await tester.pump(const Duration(seconds: 4));

        expect(find.byType(VectorTileLayer), findsOneWidget);
        expect(find.byType(TileLayer), findsNWidgets(2));
        expect(find.textContaining('OpenStreetMap'), findsOneWidget);
        expect(find.textContaining('OpenMapTiles'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
        service.dispose();
      },
    );
  });
}
