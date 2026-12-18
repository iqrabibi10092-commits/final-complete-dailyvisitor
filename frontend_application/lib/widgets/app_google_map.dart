import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

typedef MapCreatedCallback = void Function(GoogleMapController controller);

/// Platform-safe Google Map wrapper for DailyVisitor.
/// Renders official GoogleMap on Android/iOS/Web, and supports test-builder in headless widget tests.
class AppGoogleMap extends StatelessWidget {
  final CameraPosition initialCameraPosition;
  final Set<Marker> markers;
  final MapCreatedCallback? onMapCreated;
  final ArgumentCallback<LatLng>? onTap;
  final bool myLocationEnabled;
  final bool myLocationButtonEnabled;
  final bool zoomControlsEnabled;
  final Widget Function(BuildContext context)? testBuilder;

  const AppGoogleMap({
    super.key,
    required this.initialCameraPosition,
    this.markers = const <Marker>{},
    this.onMapCreated,
    this.onTap,
    this.myLocationEnabled = false,
    this.myLocationButtonEnabled = false,
    this.zoomControlsEnabled = true,
    this.testBuilder,
  });

  @override
  Widget build(BuildContext context) {
    if (testBuilder != null) {
      return testBuilder!(context);
    }

    return GoogleMap(
      initialCameraPosition: initialCameraPosition,
      markers: markers,
      onMapCreated: onMapCreated,
      onTap: onTap,
      myLocationEnabled: myLocationEnabled,
      myLocationButtonEnabled: myLocationButtonEnabled,
      zoomControlsEnabled: zoomControlsEnabled,
      mapToolbarEnabled: false,
      compassEnabled: true,
    );
  }
}
