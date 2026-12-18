class ResidentProviderModel {
  int providerId;
  int userId;
  String providerName;
  String serviceName;
  String subService;
  String distance;
  String rating;
  String price;
  String availableTime;
  String feedback;
  String? providerImage;
  double averageRating;
  int totalRatings;
  List<Map<String, dynamic>> schedule;

  ResidentProviderModel({
    required this.providerId,
    required this.userId,
    required this.providerName,
    required this.serviceName,
    required this.subService,
    required this.distance,
    required this.rating,
    required this.price,
    required this.availableTime,
    required this.feedback,
    this.providerImage,
    this.averageRating = 0.0,
    this.totalRatings = 0,
    required this.schedule,
  });
}
