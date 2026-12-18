import 'package:flutter/material.dart';
import '../../services/global.dart';
import '../common/location_picker_view.dart';

class ProviderLocation extends StatelessWidget {
  final ApiGetFn? apiGet;
  final ApiPutFn? apiPut;
  final PlaceSearchFn? searchPlaces;
  final ReverseGeocodeFn? reverseGeocode;
  final Future<void> Function(BuildContext context)? onLocationSaved;

  const ProviderLocation({
    super.key,
    this.apiGet,
    this.apiPut,
    this.searchPlaces,
    this.reverseGeocode,
    this.onLocationSaved,
  });

  @override
  Widget build(BuildContext context) {
    final userId = currentUser?.userId;
    final endpoint = userId != null
        ? '/api/provider/location/$userId'
        : '/api/provider/location/0';

    return LocationPickerView(
      title: 'My Location',
      role: 'PROVIDER',
      locationApiEndpoint: endpoint,
      apiGet: apiGet,
      apiPut: apiPut,
      searchPlaces: searchPlaces,
      reverseGeocode: reverseGeocode,
      onLocationSaved: onLocationSaved,
    );
  }
}
