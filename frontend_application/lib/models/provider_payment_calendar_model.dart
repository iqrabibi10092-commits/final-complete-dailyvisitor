class ProviderPaymentModel {
  final String clientName;
  final String houseName;
  final String service;
  final String quantity;

  final int regularAmount;
  final int extraAmount;

  final int totalAmount;

  final String paymentStatus;

  final int completedDays;
  final int totalDays;

  final String serviceStatus;

  const ProviderPaymentModel({
    required this.clientName,
    required this.houseName,
    required this.service,
    required this.quantity,
    required this.regularAmount,
    required this.extraAmount,
    required this.totalAmount,
    required this.paymentStatus,
    required this.completedDays,
    required this.totalDays,
    required this.serviceStatus,
  });
}