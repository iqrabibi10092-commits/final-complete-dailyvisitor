class ProviderLocationHistoryModel {
  final int id;
  final int providerUserId;
  final double latitude;
  final double longitude;
  final String createdAt;
  final String createdAtLocal;

  ProviderLocationHistoryModel({
    required this.id,
    required this.providerUserId,
    required this.latitude,
    required this.longitude,
    required this.createdAt,
    required this.createdAtLocal,
  });

  factory ProviderLocationHistoryModel.fromJson(Map<String, dynamic> json) {
    return ProviderLocationHistoryModel(
      id: json['id'] is int
          ? json['id']
          : int.tryParse(json['id']?.toString() ?? '0') ?? 0,
      providerUserId: json['provider_user_id'] is int
          ? json['provider_user_id']
          : int.tryParse(json['provider_user_id']?.toString() ?? '0') ?? 0,
      latitude: json['latitude'] is num
          ? (json['latitude'] as num).toDouble()
          : double.tryParse(json['latitude']?.toString() ?? '0.0') ?? 0.0,
      longitude: json['longitude'] is num
          ? (json['longitude'] as num).toDouble()
          : double.tryParse(json['longitude']?.toString() ?? '0.0') ?? 0.0,
      createdAt: json['created_at']?.toString() ?? '',
      createdAtLocal: json['created_at_local']?.toString() ??
          json['created_at']?.toString() ??
          '',
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'provider_user_id': providerUserId,
      'latitude': latitude,
      'longitude': longitude,
      'created_at': createdAt,
      'created_at_local': createdAtLocal,
    };
  }
}

