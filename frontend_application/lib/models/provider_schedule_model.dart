class ProviderScheduleModel {
  final String day;
  final String date;
  final String time;
  final String clientName;
  final String houseName;
  final String service;
  final String quantity;
  final String distance;
  final String status;

  const ProviderScheduleModel({
    required this.day,
    required this.date,
    required this.time,
    required this.clientName,
    required this.houseName,
    required this.service,
    required this.quantity,
    required this.distance,
    required this.status,
  });
}
