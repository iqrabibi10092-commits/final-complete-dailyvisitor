class MapProviderModel {
  final int providerId;
  final int userId;
  final String providerName;
  final String providerContact;
  final String providerEmail;
  final String serviceName;
  final String subserviceName;
  final String unit;
  final double unitPrice;
  final double serviceRadiusKm;
  final String area;
  final String city;
  final String province;
  final String addressTitle;
  final double latitude;
  final double longitude;
  final String? providerImage;

  bool get hasValidCoordinates => latitude != 0.0 && longitude != 0.0;
  String get name => providerName;
  String get contact => providerContact;
  double get price => unitPrice;

  MapProviderModel({
    required this.providerId,
    required this.userId,
    required this.providerName,
    required this.providerContact,
    required this.providerEmail,
    required this.serviceName,
    required this.subserviceName,
    required this.unit,
    required this.unitPrice,
    required this.serviceRadiusKm,
    required this.area,
    required this.city,
    required this.province,
    required this.addressTitle,
    required this.latitude,
    required this.longitude,
    this.providerImage,
  });

  factory MapProviderModel.fromJson(Map<String, dynamic> json) {
    return MapProviderModel(
      providerId: json['provider_id'] is int
          ? json['provider_id']
          : int.tryParse(json['provider_id']?.toString() ?? '0') ?? 0,
      userId: json['user_id'] is int
          ? json['user_id']
          : int.tryParse(json['user_id']?.toString() ?? '0') ?? 0,
      providerName: json['provider_name']?.toString() ?? 'Service Provider',
      providerContact: json['provider_contact']?.toString() ?? '',
      providerEmail: json['provider_email']?.toString() ?? '',
      serviceName: json['service_name']?.toString() ?? 'Service',
      subserviceName: json['subservice_name']?.toString() ?? '',
      unit: json['unit']?.toString() ?? 'unit',
      unitPrice: json['unit_price'] != null
          ? (json['unit_price'] as num).toDouble()
          : 0.0,
      serviceRadiusKm: json['service_radius_km'] != null
          ? (json['service_radius_km'] as num).toDouble()
          : 10.0,
      area: json['area']?.toString() ?? '',
      city: json['city']?.toString() ?? '',
      province: json['province']?.toString() ?? '',
      addressTitle: json['address_title']?.toString() ?? '',
      latitude: json['latitude'] != null
          ? (json['latitude'] as num).toDouble()
          : 0.0,
      longitude: json['longitude'] != null
          ? (json['longitude'] as num).toDouble()
          : 0.0,
      providerImage: (json['provider_image'] ?? json['user_image'])?.toString(),
    );
  }

  String get formattedAddress {
    final parts = <String>[];
    if (addressTitle.isNotEmpty && addressTitle != area) parts.add(addressTitle);
    if (area.isNotEmpty) parts.add(area);
    if (city.isNotEmpty) parts.add(city);
    return parts.isNotEmpty ? parts.join(', ') : 'Location on Map';
  }
}
