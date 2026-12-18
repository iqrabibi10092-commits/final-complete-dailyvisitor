class ProviderServiceSettingsModel {
  int? providerId;

  int? subserviceId;
  String subserviceName;
  String unit;

  double unitPrice;
  int serviceRadiusKm;

  bool isActive;
  int activeCommitments;

  Map<String, List<int>> dayShifts;
  Map<int, String> shiftLabels;

  ProviderServiceSettingsModel({
    this.providerId,
    this.subserviceId,
    this.subserviceName = "",
    this.unit = "",
    this.unitPrice = 0,
    this.serviceRadiusKm = 0,
    this.isActive = true,
    this.activeCommitments = 0,
    this.dayShifts = const {},
    this.shiftLabels = const {},
  });
}
