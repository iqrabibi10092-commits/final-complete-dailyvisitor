//import 'dart:developer';

import 'service_day_model.dart';

class AddNewServiceModel {
  final String serviceType;
  final List<ServiceDayModel> serviceDays;
  final String price;
  final String quantity;
  final String notes;

  AddNewServiceModel({
    required this.serviceType,
    required this.serviceDays,
    required this.price,
    required this.quantity,
    required this.notes,
  });
}

