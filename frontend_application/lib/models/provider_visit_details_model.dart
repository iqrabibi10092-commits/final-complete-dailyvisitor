class ProviderVisitDetailsModel {
  final String clientName;
  final String houseName;
  final String address;
  final String service;
  final String quantity;
  final String time;
  final String distance;
  final String status;
  final String notes;

  const ProviderVisitDetailsModel({
    required this.clientName,
    required this.houseName,
    required this.address,
    required this.service,
    required this.quantity,
    required this.time,
    required this.distance,
    required this.status,
    required this.notes,
  });
}
