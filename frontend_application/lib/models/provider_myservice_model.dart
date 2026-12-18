class ProviderServiceModel {
  final String serviceType;
  final String serviceName;
  final String price;
  final String notes;

  final List<String> days;

  final Map<String, String> startTimes;
  final Map<String, String> endTimes;

  const ProviderServiceModel({
    required this.serviceType,
    required this.serviceName,
    required this.price,
    required this.notes,
    required this.days,
    required this.startTimes,
    required this.endTimes,
  });
}
