class ResidentDayDetail {
  String day;
  String startTime;
  String endTime;
  String quantity;

  ResidentDayDetail({
    required this.day,
    required this.startTime,
    required this.endTime,
    required this.quantity,
  });
}

// ============================================================
// EXTRA SERVICE
// ============================================================

class ResidentExtraService {
  String itemName;
  String quantity;

  String fromDate;
  String toDate;

  String startTime;
  String endTime;

  String instructions;
  String price;

  String status;

  // Resident can cancel remaining extra service later
  String? cancelledDate;

  ResidentExtraService({
    required this.itemName,
    required this.quantity,
    required this.fromDate,
    required this.toDate,
    required this.startTime,
    required this.endTime,
    required this.instructions,
    required this.price,
    required this.status,
    this.cancelledDate,
  });
}

// ============================================================
// MAIN RESIDENT SERVICE
// ============================================================
class ResidentServiceModel {
  String serviceName;
  String providerName; // NEW
  int subserviceId;
  String subService;
  String serviceType;
  String repeatType;
  List<Map<String, dynamic>> schedule;

  List<ResidentDayDetail> days;

  List<ResidentExtraService> extraServices;

  String price;
  String status;
  String? availabilityStartTime;
  String? availabilityEndTime;

  ResidentServiceModel({
    required this.serviceName,
    required this.providerName, // NEW
    required this.subserviceId,
    required this.subService,
    required this.serviceType,
    required this.repeatType,
    required this.schedule,
    required this.days,
    required this.extraServices,
    required this.price,
    required this.status,
    this.availabilityStartTime,
    this.availabilityEndTime,
  });
}









// class ResidentDayDetail {
//   String day;
//   String startTime;
//   String endTime;
//   String quantity;

//   ResidentDayDetail({
//     required this.day,
//     required this.startTime,
//     required this.endTime,
//     required this.quantity,
//   });
// }

// class ResidentExtraService {
//   String date;
//   String startTime;
//   String endTime;
//   String quantity;

//   ResidentExtraService({
//     required this.date,
//     required this.startTime,
//     required this.endTime,
//     required this.quantity,
//   });
// }

// class ResidentServiceModel {
//   String serviceName;
//   String subService;
//   String serviceType;
//   String repeatType;

//   List<ResidentDayDetail> days;
//   List<ResidentExtraService> extraServices;

//   String price;
//   String status;

//   ResidentServiceModel({
//     required this.serviceName,
//     required this.subService,
//     required this.serviceType,
//     required this.repeatType,
//     required this.days,
//     required this.extraServices,
//     required this.price,
//     required this.status,
//   });
// }