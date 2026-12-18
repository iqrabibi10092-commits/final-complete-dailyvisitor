class UserModel {
  int? userId;
  String userName;
  String userEmail;
  String userPassword;
  String? gender;
  String? contactNo;
  String role;
  String? serviceName;
  String? userImage;
  bool? hasSavedLocation;

  UserModel({
    this.userId,
    required this.userName,
    required this.userEmail,
    required this.userPassword,
    this.gender,
    this.contactNo,
    required this.role,
    this.serviceName,
    this.userImage,
    this.hasSavedLocation,
  });

  factory UserModel.fromJson(Map<String, dynamic> json) {
    final rawHasSaved = json['has_saved_location'];
    return UserModel(
      userId: json['user_id'],
      userName: json['user_name'],
      userEmail: json['user_email'],
      userPassword: "",
      gender: json['gender'],
      contactNo: json['contact_no'],
      role: json['role'],
      serviceName: json["service_name"],
      userImage: json['user_image'],
      hasSavedLocation: rawHasSaved == null
          ? null
          : (rawHasSaved == true ||
              rawHasSaved == 1 ||
              rawHasSaved.toString().toLowerCase() == 'true'),
    );
  }
}
