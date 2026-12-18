class CustomerAddressModel {
  final int? addressId;
  final String? houseName;
  final String? area;
  final String? city;
  final String? province;
  final double? latitude;
  final double? longitude;
  final String locationType;
  final String formattedAddress;

  const CustomerAddressModel({
    this.addressId,
    this.houseName,
    this.area,
    this.city,
    this.province,
    this.latitude,
    this.longitude,
    this.locationType = 'Home',
    required this.formattedAddress,
  });

  factory CustomerAddressModel.fromJson(Map<String, dynamic> json) {
    final houseName = (json['house_name'] ?? json['title'])?.toString();
    final area = json['area']?.toString();
    final city = json['city']?.toString();
    final province = json['province']?.toString();
    final rawFormatted = json['formatted_address']?.toString().trim();
    final computedFormatted = (rawFormatted != null && rawFormatted.isNotEmpty)
        ? rawFormatted
        : [houseName, area, city, province]
            .map((p) => (p ?? '').trim())
            .where((p) => p.isNotEmpty && p != 'Not available')
            .join(', ');
    return CustomerAddressModel(
      addressId: json['address_id'] is int
          ? json['address_id'] as int
          : int.tryParse(json['address_id']?.toString() ?? ''),
      houseName: houseName,
      area: area,
      city: city,
      province: province,
      latitude: json['latitude'] != null
          ? (json['latitude'] as num).toDouble()
          : null,
      longitude: json['longitude'] != null
          ? (json['longitude'] as num).toDouble()
          : null,
      locationType: json['location_type']?.toString() ?? 'Home',
      formattedAddress:
          computedFormatted.isNotEmpty ? computedFormatted : 'Address not available',
    );
  }
}

class CustomerSubscribedServiceModel {
  final int requestId;
  final String serviceName;
  final String parentService;
  final String displayService;
  final String subserviceUnit;
  final String status;
  final String subscriptionState;
  final String? startDate;
  final String? createdAt;
  final double? servicePrice;
  final String? priceUnit;
  final String requestKind;
  final String? shift;
  final String? fromTime;
  final String? toTime;
  final List<String> deliveryDays;
  final String? quantity;
  final Map<String, dynamic>? terminationRequest;
  final Map<String, dynamic>? activeTemporaryPause;
  final List<Map<String, dynamic>> temporaryPauses;
  final bool isTemporarilyPausedToday;
  final List<Map<String, dynamic>> visits;
  final String? todayDate;
  final String todayAttendanceStatus;
  final Map<String, dynamic>? todayAttendance;

  const CustomerSubscribedServiceModel({
    required this.requestId,
    required this.serviceName,
    required this.parentService,
    required this.displayService,
    required this.subserviceUnit,
    required this.status,
    this.subscriptionState = 'Active',
    this.startDate,
    this.createdAt,
    this.servicePrice,
    this.priceUnit,
    this.requestKind = 'Regular',
    this.shift,
    this.fromTime,
    this.toTime,
    this.deliveryDays = const [],
    this.quantity,
    this.terminationRequest,
    this.activeTemporaryPause,
    this.temporaryPauses = const [],
    this.isTemporarilyPausedToday = false,
    this.visits = const [],
    this.todayDate,
    this.todayAttendanceStatus = 'Scheduled',
    this.todayAttendance,
  });

  factory CustomerSubscribedServiceModel.fromJson(Map<String, dynamic> json) {
    final rawDays = json['delivery_days'];
    final days = rawDays is List
        ? rawDays
              .map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList()
        : <String>[];
    final rawVisits = json['visits'];
    final parsedVisits = rawVisits is List
        ? rawVisits
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
        : <Map<String, dynamic>>[];

    return CustomerSubscribedServiceModel(
      requestId: json['request_id'] is int
          ? json['request_id'] as int
          : int.tryParse(json['request_id']?.toString() ?? '0') ?? 0,
      serviceName: json['service_name']?.toString() ?? '',
      parentService: json['parent_service']?.toString() ?? '',
      displayService:
          json['display_service']?.toString() ??
          (json['service_name']?.toString() ?? 'Service'),
      subserviceUnit: json['subservice_unit']?.toString() ?? '',
      status: json['status']?.toString() ?? 'Active',
      subscriptionState: json['subscription_state']?.toString() ?? 'Active',
      startDate: json['start_date']?.toString(),
      createdAt: json['created_at']?.toString(),
      servicePrice: json['service_price'] != null
          ? (json['service_price'] as num).toDouble()
          : null,
      priceUnit: json['price_unit']?.toString(),
      requestKind: json['request_kind']?.toString() ?? 'Regular',
      shift: json['shift']?.toString(),
      fromTime: json['from_time']?.toString(),
      toTime: json['to_time']?.toString(),
      deliveryDays: days,
      quantity: json['quantity']?.toString(),
      terminationRequest: json['termination_request'] is Map
          ? Map<String, dynamic>.from(json['termination_request'] as Map)
          : null,
      activeTemporaryPause: json['active_temporary_pause'] is Map
          ? Map<String, dynamic>.from(json['active_temporary_pause'] as Map)
          : null,
      temporaryPauses: json['temporary_pauses'] is List
          ? (json['temporary_pauses'] as List)
                .whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList()
          : const [],
      isTemporarilyPausedToday: json['is_temporarily_paused_today'] == true,
      visits: parsedVisits,
      todayDate: json['today_date']?.toString(),
      todayAttendanceStatus:
          json['today_attendance_status']?.toString() ?? 'Scheduled',
      todayAttendance: json['today_attendance'] is Map
          ? Map<String, dynamic>.from(json['today_attendance'] as Map)
          : null,
    );
  }

  String get residentName => residentName;

  String? get residentImage => null;

  int get residentId => residentId;
}

class ProviderLiveLocationModel {
  final double latitude;
  final double longitude;
  final double? accuracy;
  final String? updatedAt;

  const ProviderLiveLocationModel({
    required this.latitude,
    required this.longitude,
    this.accuracy,
    this.updatedAt,
  });

  factory ProviderLiveLocationModel.fromJson(Map<String, dynamic> json) {
    return ProviderLiveLocationModel(
      latitude: json['latitude'] != null
          ? (json['latitude'] as num).toDouble()
          : 0.0,
      longitude: json['longitude'] != null
          ? (json['longitude'] as num).toDouble()
          : 0.0,
      accuracy: json['accuracy'] != null
          ? (json['accuracy'] as num).toDouble()
          : null,
      updatedAt: json['updated_at']?.toString(),
    );
  }
}

class ProviderCustomerModel {
  final int residentId;
  final String residentName;
  final String? residentEmail;
  final String? residentContact;
  final String? residentGender;
  final String? residentImage;
  final CustomerAddressModel address;
  final List<CustomerSubscribedServiceModel> services;
  final String geofenceStatus; // 'inside' | 'outside' | 'unknown'
  final int? distanceMeters;
  final String? lastTransitionTime;

  bool get hasValidCoordinates =>
      address.latitude != null && address.longitude != null;

  bool get isInsideGeofence => geofenceStatus == 'inside';

  const ProviderCustomerModel({
    required this.residentId,
    required this.residentName,
    this.residentEmail,
    this.residentContact,
    this.residentGender,
    this.residentImage,
    required this.address,
    required this.services,
    this.geofenceStatus = 'unknown',
    this.distanceMeters,
    this.lastTransitionTime,
  });

  factory ProviderCustomerModel.fromJson(Map<String, dynamic> json) {
    final rawAddress = json['address'] is Map
        ? Map<String, dynamic>.from(json['address'] as Map)
        : <String, dynamic>{};
    final rawServices = json['services'] as List? ?? [];

    return ProviderCustomerModel(
      residentId: json['resident_id'] is int
          ? json['resident_id'] as int
          : int.tryParse(json['resident_id']?.toString() ?? '0') ?? 0,
      residentName: json['resident_name']?.toString() ?? 'Resident',
      residentEmail: json['resident_email']?.toString(),
      residentContact: json['resident_contact']?.toString(),
      residentGender: json['resident_gender']?.toString(),
      residentImage: json['resident_image']?.toString(),
      address: CustomerAddressModel.fromJson(rawAddress),
      services: rawServices
          .whereType<Map>()
          .map(
            (item) => CustomerSubscribedServiceModel.fromJson(
              Map<String, dynamic>.from(item),
            ),
          )
          .toList(),
      geofenceStatus:
          json['geofence_status']?.toString().toLowerCase() ?? 'unknown',
      distanceMeters: json['distance_meters'] is int
          ? json['distance_meters'] as int
          : int.tryParse(json['distance_meters']?.toString() ?? ''),
      lastTransitionTime: json['last_transition_time']?.toString(),
    );
  }
}
