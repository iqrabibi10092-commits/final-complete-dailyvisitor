class ProviderNotificationModel {
  final String title;
  final String message;
  final String time;
  final String type;
  final bool isRead;

  const ProviderNotificationModel({
    required this.title,
    required this.message,
    required this.time,
    required this.type,
    required this.isRead,
  });
}
