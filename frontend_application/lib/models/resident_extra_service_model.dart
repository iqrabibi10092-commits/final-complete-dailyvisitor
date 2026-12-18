class ResidentExtraServiceModel {
  String itemName;
  String quantity;

  String fromDate;
  String toDate;

  String startTime;
  String endTime;

  String instructions;
  String price;
  String status;

  ResidentExtraServiceModel({
    required this.itemName,
    required this.quantity,
    required this.fromDate,
    required this.toDate,
    required this.startTime,
    required this.endTime,
    required this.instructions,
    required this.price,
    required this.status,
  });
}