class ProviderVisitModel {
  final int requestId;
  final int? visitId;
  final String clientName;
  final String visitorName;
  final String houseName;
  final String? area;
  final String? city;
  final String service;
  final String quantity;
  final String date;
  final String time;
  final String? toTime;
  final String? shift;
  final String status;
  final String? reason;
  final bool isAlternativeProvider;
  final bool isOriginalProvider;
  final double? distanceKm;
  final String? distanceDisplay;
  final int? priorityRank;
  final String? priorityReason;
  final bool isOverdue;
  final bool isUpcoming;
  final bool isInProgress;
  final bool isStopped;
  final bool isArrived;
  final bool isCompleted;
  final String? destinationAddress;
  final double? destinationLat;
  final double? destinationLon;
  final bool isLocationConfigured;
  final String? residentMessage;
  final String? residentImage;
  final int? attendanceId;
  final int? residentId;
  final Map<String, dynamic>? alternativeProduct;
  final Map<String, dynamic>? myRating;
  final String? attendanceStatus;
  final int? secondsRemaining;
  final String? confirmationDeadline;
  final String? disputeReason;
  final bool isDelayed;
  final int? delayMinutes;
  final bool isSharedDelivery;
  final String? originalResidentName;
  final int? deliverToUserId;
  final String? deliverToName;
  final String? sharedNote;
  final String requestKind;

  bool get isExtra => requestKind.trim().toLowerCase() == 'extra';

  const ProviderVisitModel({
    required this.requestId,
    this.visitId,
    this.attendanceId,
    this.residentId,
    this.alternativeProduct,
    this.myRating,
    required this.clientName,
    String? visitorName,
    required this.houseName,
    this.area,
    this.city,
    required this.service,
    required this.quantity,
    required this.date,
    required this.time,
    this.toTime,
    this.shift,
    required this.status,
    this.reason,
    this.isAlternativeProvider = false,
    this.isOriginalProvider = false,
    this.distanceKm,
    this.distanceDisplay,
    this.priorityRank,
    this.priorityReason,
    this.isOverdue = false,
    this.isUpcoming = false,
    this.isInProgress = false,
    this.isStopped = false,
    this.isArrived = false,
    this.isCompleted = false,
    this.destinationAddress,
    this.destinationLat,
    this.destinationLon,
    this.isLocationConfigured = false,
    this.residentMessage,
    this.residentImage,
    this.attendanceStatus,
    this.secondsRemaining,
    this.confirmationDeadline,
    this.disputeReason,
    this.isDelayed = false,
    this.delayMinutes,
    this.isSharedDelivery = false,
    this.originalResidentName,
    this.deliverToUserId,
    this.deliverToName,
    this.sharedNote,
    this.requestKind = 'Regular',
  }) : visitorName = visitorName ?? clientName;

  String get areaCityDisplay {
    final parts = [area, city].where((p) => p != null && p.trim().isNotEmpty).toList();
    if (parts.isNotEmpty) return parts.join(', ');
    if (destinationAddress != null &&
        destinationAddress!.trim().isNotEmpty &&
        !destinationAddress!.toLowerCase().contains('not configured')) {
      return destinationAddress!;
    }
    return houseName.isNotEmpty ? houseName : 'Location not configured';
  }

  String get deliveryWindowDisplay {
    if (toTime != null && toTime!.isNotEmpty && toTime != time) {
      return '$time - $toTime${shift != null && shift!.isNotEmpty ? ' ($shift)' : ''}';
    }
    if (shift != null && shift!.isNotEmpty) {
      return '$time ($shift)';
    }
    return time;
  }

  ProviderVisitModel copyWith({
    int? requestId,
    int? visitId,
    String? clientName,
    String? visitorName,
    String? houseName,
    String? area,
    String? city,
    String? service,
    String? quantity,
    String? date,
    String? time,
    String? toTime,
    String? shift,
    String? status,
    String? reason,
    bool? isAlternativeProvider,
    bool? isOriginalProvider,
    double? distanceKm,
    String? distanceDisplay,
    int? priorityRank,
    String? priorityReason,
    bool? isOverdue,
    bool? isUpcoming,
    bool? isInProgress,
    bool? isStopped,
    bool? isArrived,
    bool? isCompleted,
    String? destinationAddress,
    double? destinationLat,
    double? destinationLon,
    bool? isLocationConfigured,
    String? residentMessage,
    String? residentImage,
    String? attendanceStatus,
    int? secondsRemaining,
    String? confirmationDeadline,
    String? disputeReason,
    bool? isDelayed,
    int? delayMinutes,
  }) {
    return ProviderVisitModel(
      requestId: requestId ?? this.requestId,
      visitId: visitId ?? this.visitId,
      clientName: clientName ?? this.clientName,
      visitorName: visitorName ?? this.visitorName,
      houseName: houseName ?? this.houseName,
      area: area ?? this.area,
      city: city ?? this.city,
      service: service ?? this.service,
      quantity: quantity ?? this.quantity,
      date: date ?? this.date,
      time: time ?? this.time,
      toTime: toTime ?? this.toTime,
      shift: shift ?? this.shift,
      status: status ?? this.status,
      reason: reason ?? this.reason,
      isAlternativeProvider: isAlternativeProvider ?? this.isAlternativeProvider,
      isOriginalProvider: isOriginalProvider ?? this.isOriginalProvider,
      distanceKm: distanceKm ?? this.distanceKm,
      distanceDisplay: distanceDisplay ?? this.distanceDisplay,
      priorityRank: priorityRank ?? this.priorityRank,
      priorityReason: priorityReason ?? this.priorityReason,
      isOverdue: isOverdue ?? this.isOverdue,
      isUpcoming: isUpcoming ?? this.isUpcoming,
      isInProgress: isInProgress ?? this.isInProgress,
      isStopped: isStopped ?? this.isStopped,
      isArrived: isArrived ?? this.isArrived,
      isCompleted: isCompleted ?? this.isCompleted,
      destinationAddress: destinationAddress ?? this.destinationAddress,
      destinationLat: destinationLat ?? this.destinationLat,
      destinationLon: destinationLon ?? this.destinationLon,
      isLocationConfigured: isLocationConfigured ?? this.isLocationConfigured,
      residentMessage: residentMessage ?? this.residentMessage,
      residentImage: residentImage ?? this.residentImage,
      attendanceStatus: attendanceStatus ?? this.attendanceStatus,
      secondsRemaining: secondsRemaining ?? this.secondsRemaining,
      confirmationDeadline: confirmationDeadline ?? this.confirmationDeadline,
      disputeReason: disputeReason ?? this.disputeReason,
      isDelayed: isDelayed ?? this.isDelayed,
      delayMinutes: delayMinutes ?? this.delayMinutes,
      alternativeProduct: alternativeProduct,
    );
  }

  factory ProviderVisitModel.fromJson(Map<String, dynamic> json) {
    final requestId = int.tryParse(
      json['request_id']?.toString() ?? json['visit_id']?.toString() ?? '',
    );
    if (requestId == null) {
      throw const FormatException('A request ID is missing.');
    }
    final client =
        json['client_name']?.toString() ??
        json['visitor_name']?.toString() ??
        json['resident_name']?.toString() ??
        'Resident';
    final destCoords = json['destination_coordinates'] is Map
        ? json['destination_coordinates']
        : (json['visitor_coordinates'] is Map
            ? json['visitor_coordinates']
            : null);
    final destLat = double.tryParse(
      destCoords?['latitude']?.toString() ??
          json['resident_lat']?.toString() ??
          json['destination_lat']?.toString() ??
          '',
    );
    final destLon = double.tryParse(
      destCoords?['longitude']?.toString() ??
          json['resident_lon']?.toString() ??
          json['destination_lon']?.toString() ??
          '',
    );
    final isConfigured = json['is_location_configured'] == true ||
        json['is_location_configured'] == 1 ||
        json['is_location_configured']?.toString().toLowerCase() == 'true' ||
        (destLat != null && destLon != null) ||
        (json['destination_address'] != null &&
            json['destination_address'].toString().trim().isNotEmpty &&
            !json['destination_address']
                .toString()
                .toLowerCase()
                .contains('not configured'));
    final statusStr = json['status']?.toString() ?? 'Pending';
    final isArrived = json['is_arrived'] == true ||
        statusStr == 'Arrived' ||
        json['visit_status'] == 'Arrived';

    return ProviderVisitModel(
      requestId: requestId,
      visitId:
          int.tryParse(json['visit_id']?.toString() ?? '') ?? requestId,
      clientName: client,
      visitorName: json['visitor_name']?.toString() ?? client,
      houseName: json['house_name']?.toString() ?? 'Resident home',
      area: json['area']?.toString() ?? json['resident_area']?.toString(),
      city: json['city']?.toString() ?? json['resident_city']?.toString(),
      service:
          json['service']?.toString() ??
          json['service_name']?.toString() ??
          'Service',
      quantity: json['quantity']?.toString() ?? '',
      date: json['service_date']?.toString() ?? json['date']?.toString() ?? '',
      time: json['time']?.toString() ?? json['start_time']?.toString() ?? '',
      toTime: json['to_time']?.toString() ?? json['end_time']?.toString(),
      shift: json['shift']?.toString(),
      status: statusStr,
      reason: json['reason']?.toString(),
      isAlternativeProvider: json['is_alternative_provider'] == true,
      isOriginalProvider: json['is_original_provider'] == true,
      distanceKm: double.tryParse(json['distance_km']?.toString() ?? ''),
      distanceDisplay: json['distance_display']?.toString(),
      priorityRank: int.tryParse(json['priority_rank']?.toString() ?? ''),
      priorityReason: json['priority_reason']?.toString(),
      isOverdue: json['is_overdue'] == true,
      isUpcoming: json['is_upcoming'] == true,
      isInProgress: json['is_in_progress'] == true || statusStr == 'In Progress',
      isStopped: json['is_stopped'] == true || statusStr == 'Stopped',
      isArrived: isArrived,
      isCompleted: json['is_completed'] == true || statusStr == 'Completed',
      destinationAddress: json['destination_address']?.toString(),
      destinationLat: destLat,
      destinationLon: destLon,
      isLocationConfigured: isConfigured,
      residentMessage: json['resident_message']?.toString(),
      residentImage: (json['resident_image'] ?? json['user_image'])?.toString(),
      attendanceId: json['attendance_id'] is int
          ? json['attendance_id'] as int
          : int.tryParse(json['attendance_id']?.toString() ?? ''),
      residentId: json['resident_id'] is int
          ? json['resident_id'] as int
          : int.tryParse(json['resident_id']?.toString() ?? ''),
      myRating: json['my_rating'] is Map
          ? Map<String, dynamic>.from(json['my_rating'] as Map)
          : null,
      alternativeProduct: json['alternative_product'] is Map
          ? Map<String, dynamic>.from(json['alternative_product'] as Map)
          : null,
      attendanceStatus: json['attendance_status']?.toString(),
      secondsRemaining: json['seconds_remaining'] is int
          ? json['seconds_remaining'] as int
          : int.tryParse(json['seconds_remaining']?.toString() ?? ''),
      confirmationDeadline: json['confirmation_deadline']?.toString(),
      disputeReason: json['dispute_reason']?.toString(),
      isDelayed: json['is_delayed'] == true || json['is_delayed'] == 1,
      delayMinutes: json['delay_minutes'] is int
          ? json['delay_minutes'] as int
          : int.tryParse(json['delay_minutes']?.toString() ?? ''),
      isSharedDelivery: json['is_shared_delivery'] == true,
      originalResidentName: json['original_resident_name']?.toString(),
      deliverToUserId: json['deliver_to_user_id'] is int
          ? json['deliver_to_user_id'] as int
          : int.tryParse(json['deliver_to_user_id']?.toString() ?? ''),
      deliverToName: json['deliver_to_name']?.toString(),
      sharedNote: json['shared_note']?.toString(),
      requestKind: (json['request_kind'] ?? 'Regular').toString(),
    );
  }
}
