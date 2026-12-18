class ServiceModel {
  final int serviceId;
  final String serviceName;
  final String unit;
  final String category;

  ServiceModel({
    required this.serviceId,
    required this.serviceName,
    required this.unit,
    this.category = "",
  });
}
