import 'package:flutter/material.dart';

import '../../widgets/emergency_contact_card.dart';
import '../../widgets/profile_avatar.dart';
import '../../widgets/rating_dialog.dart';
import '../../widgets/suggest_alternative_product_dialog.dart';
import '../../widgets/user_reputation_sheet.dart';

class ProviderVisitDetails extends StatefulWidget {
  final String clientName;
  final String time;
  final String quantity;
  final String distance;
  final String service;
  final String status;
  final String? reason;
  final String? destinationAddress;
  final String? residentMessage;
  final String? date;
  final String? deliveryWindow;
  final String? area;
  final String? city;
  final String? houseName;
  final double? destinationLat;
  final double? destinationLon;
  final int? priorityRank;
  final String? priorityReason;
  final String? residentImage;
  final int? attendanceId;
  final String? attendanceStatus;
  final int? residentId;
  final int? requestId;
  final Map<String, dynamic>? alternativeProduct;
  final Map<String, dynamic>? myRating;

  const ProviderVisitDetails({
    super.key,
    required this.clientName,
    required this.time,
    required this.quantity,
    required this.distance,
    required this.service,
    required this.status,
    this.reason,
    this.destinationAddress,
    this.residentMessage,
    this.date,
    this.deliveryWindow,
    this.area,
    this.city,
    this.houseName,
    this.destinationLat,
    this.destinationLon,
    this.priorityRank,
    this.priorityReason,
    this.residentImage,
    this.attendanceId,
    this.attendanceStatus,
    this.residentId,
    this.requestId,
    this.alternativeProduct,
    this.myRating,
  });

  @override
  State<ProviderVisitDetails> createState() => _ProviderVisitDetailsState();
}

class _ProviderVisitDetailsState extends State<ProviderVisitDetails> {
  Map<String, dynamic>? _currentRating;
  Map<String, dynamic>? _altProduct;

  @override
  void initState() {
    super.initState();
    _currentRating = widget.myRating != null
        ? Map<String, dynamic>.from(widget.myRating!)
        : null;
    _altProduct = widget.alternativeProduct != null
        ? Map<String, dynamic>.from(widget.alternativeProduct!)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final clientName = widget.clientName;
    final time = widget.time;
    final quantity = widget.quantity;
    final distance = widget.distance;
    final service = widget.service;
    final status = widget.status;
    final reason = widget.reason;
    final destinationAddress = widget.destinationAddress;
    final residentMessage = widget.residentMessage;
    final date = widget.date;
    final deliveryWindow = widget.deliveryWindow;
    final area = widget.area;
    final city = widget.city;
    final houseName = widget.houseName;
    final destinationLat = widget.destinationLat;
    final destinationLon = widget.destinationLon;
    final priorityRank = widget.priorityRank;
    final priorityReason = widget.priorityReason;
    final residentImage = widget.residentImage;
    final isEligibleToRate = widget.attendanceId != null &&
        (widget.attendanceStatus == 'Confirmed' ||
            widget.attendanceStatus == 'Auto-confirmed');
    return Scaffold(
      backgroundColor: Colors.grey[100],

      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,

        title: const Text(
          "Visit Details",
          style: TextStyle(
            fontWeight: FontWeight.bold,
          ),
        ),
      ),

      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            // ==================================================
            // CUSTOMER
            // ==================================================

            Card(
              elevation: 2,

              child: Padding(
                padding: const EdgeInsets.all(18),

                child: Row(
                  children: [
                    ProfileAvatar(
                      imageUrl: residentImage,
                      name: clientName,
                      radius: 28,
                    ),

                    const SizedBox(width: 15),

                    Expanded(
                      child: Column(
                        crossAxisAlignment:
                            CrossAxisAlignment.start,

                        children: [

                          Text(
                            clientName,

                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),

                          const SizedBox(height: 4),

                          Text(
                            "$clientName's House",

                            style: TextStyle(
                              fontSize: 15,
                              color: Colors.grey[700],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ==================================================
            // VISIT INFORMATION
            // ==================================================

            const Text(
              "Visit Information",

              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 12),

            Card(
              elevation: 2,

              child: Padding(
                padding: const EdgeInsets.all(15),

                child: Column(
                  children: [

                    detailRow(
                      Icons.miscellaneous_services,
                      "Service",
                      service,
                    ),

                    const Divider(),

                    detailRow(
                      Icons.production_quantity_limits,
                      "Quantity",
                      quantity,
                    ),

                    if (date != null && date!.isNotEmpty) ...[
                      const Divider(),
                      detailRow(
                        Icons.calendar_today,
                        "Visit Date",
                        date!,
                      ),
                    ],

                    const Divider(),

                    detailRow(
                      Icons.access_time,
                      "Visit Time",
                      time,
                    ),

                    if (deliveryWindow != null &&
                        deliveryWindow!.isNotEmpty &&
                        deliveryWindow != time) ...[
                      const Divider(),
                      detailRow(
                        Icons.schedule,
                        "Delivery Window",
                        deliveryWindow!,
                      ),
                    ],

                    if ((area != null && area!.isNotEmpty) ||
                        (city != null && city!.isNotEmpty)) ...[
                      const Divider(),
                      detailRow(
                        Icons.location_city,
                        "Area / City",
                        [area, city].where((p) => p != null && p.isNotEmpty).join(", "),
                      ),
                    ],

                    const Divider(),

                    detailRow(
                      Icons.place,
                      "Delivery Address",
                      destinationAddress ?? "Location unconfigured",
                    ),

                    const Divider(),

                    detailRow(
                      Icons.directions,
                      "Distance",
                      distance,
                    ),

                    const Divider(),

                    detailRow(
                      Icons.check_circle,
                      "Status",
                      status,
                    ),

                    if (priorityRank != null) ...[
                      const Divider(),
                      detailRow(
                        Icons.star,
                        "Priority Order",
                        "#$priorityRank${priorityReason != null && priorityReason!.isNotEmpty ? ' ($priorityReason)' : ''}",
                      ),
                    ],
                  ],
                ),
              ),
            ),

            if (residentMessage != null && residentMessage!.isNotEmpty) ...[
              const SizedBox(height: 20),

              const Text(
                "Resident Gate / Delivery Instructions",
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const SizedBox(height: 12),

              Card(
                elevation: 2,
                color: Colors.amber.shade50,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: Colors.amber.shade300),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(15),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.mark_chat_unread_outlined,
                        color: Colors.brown,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          residentMessage!,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Colors.brown,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],

            // ==================================================
            // UNAVAILABLE REASON
            // ==================================================

            if ((status == "Service Unavailable" || status == "Unable") &&
                reason != null &&
                reason!.isNotEmpty) ...[
              const SizedBox(height: 20),

              const Text(
                "Emergency / Unavailable Reason",

                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.bold,
                ),
              ),

              const SizedBox(height: 12),

              Card(
                elevation: 2,

                child: Padding(
                  padding: const EdgeInsets.all(15),

                  child: Row(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,

                    children: [

                      const Icon(
                        Icons.warning,
                        color: Colors.red,
                      ),

                      const SizedBox(width: 10),

                      Expanded(
                        child: Text(
                          reason!,

                          style: const TextStyle(
                            fontSize: 15,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],

            const SizedBox(height: 20),

            // ==================================================
            // NOTES
            // ==================================================

            const Text(
              "Notes",

              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 12),

            Card(
              elevation: 2,

              child: Padding(
                padding: const EdgeInsets.all(15),

                child: Row(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,

                  children: [

                    const Icon(
                      Icons.notes,
                      color: Colors.blue,
                    ),

                    const SizedBox(width: 10),

                    Expanded(
                      child: Text(
                        "Please provide the service on time.",

                        style: TextStyle(
                          fontSize: 15,
                          color: Colors.grey[700],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 25),

            // ==================================================
            // VIEW LOCATION
            // ==================================================

            SizedBox(
              width: double.infinity,
              height: 50,

              child: ElevatedButton.icon(
                onPressed: () {
                  final hasCoords = destinationLat != null && destinationLon != null;
                  showModalBottomSheet(
                    context: context,
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                    ),
                    builder: (modalContext) => Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                hasCoords ? Icons.location_on : Icons.location_off,
                                color: hasCoords ? Colors.green : Colors.red,
                                size: 28,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                hasCoords ? "Delivery Coordinates" : "Location Info",
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Text(
                            destinationAddress ?? "No address configured",
                            style: const TextStyle(fontSize: 14, color: Colors.black87),
                          ),
                          const SizedBox(height: 10),
                          if (hasCoords) ...[
                            Text(
                              "Latitude: $destinationLat\nLongitude: $destinationLon",
                              style: const TextStyle(
                                fontSize: 13,
                                fontFamily: "monospace",
                                color: Colors.blueGrey,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              "Distance: $distance",
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Colors.green,
                              ),
                            ),
                          ] else ...[
                            Text(
                              "Resident has not pinned exact GPS delivery coordinates yet.",
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade600,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: () => Navigator.pop(modalContext),
                              child: const Text("Close"),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },

                icon: const Icon(
                  Icons.location_on,
                ),

                label: const Text(
                  "View Location Info",

                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,

                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
            if (isEligibleToRate) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 46,
                child: OutlinedButton.icon(
                  key: Key('visit_details_rate_resident_${widget.attendanceId}'),
                  onPressed: () async {
                    final saved = await showRatingDialog(
                      context,
                      attendanceId: widget.attendanceId!,
                      targetName: clientName,
                      targetRoleLabel: 'Resident',
                      existingRating: _currentRating,
                    );
                    if (saved != null && mounted) {
                      setState(() => _currentRating = saved);
                    }
                  },
                  icon: Icon(
                    _currentRating != null ? Icons.edit : Icons.star_rate_rounded,
                    color: Colors.amber.shade800,
                  ),
                  label: Text(
                    _currentRating != null
                        ? 'Edit Resident Rating (★ ${_currentRating!['stars']})'
                        : 'Rate Resident',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
            if (widget.requestId != null &&
                widget.date != null &&
                status != 'Completed' &&
                status != 'Confirmed' &&
                status != 'Auto-confirmed') ...[
              const SizedBox(height: 12),
              if (_altProduct != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Alternative Product (${_altProduct!['status']}): ${_altProduct!['alternative_product_name']}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _altProduct!['status'] == 'Approved'
                          ? Colors.green.shade800
                          : (_altProduct!['status'] == 'Rejected'
                              ? Colors.red.shade700
                              : Colors.orange.shade900),
                    ),
                  ),
                ),
              if (_altProduct == null || _altProduct!['status'] == 'Rejected')
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final created = await showSuggestAlternativeProductDialog(
                        context,
                        requestId: widget.requestId!,
                        deliveryDate: widget.date!,
                      );
                      if (created != null && mounted) {
                        setState(() => _altProduct = created);
                      }
                    },
                    icon: const Icon(Icons.swap_horiz, size: 18),
                    label: const Text('Suggest Alternative'),
                  ),
                ),
            ],
            if (widget.residentId != null) ...[
              const SizedBox(height: 12),
              ProviderEmergencyContactCard(
                residentId: widget.residentId!,
                serviceDate: widget.date,
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  onPressed: () => showUserReputationSheet(
                    context,
                    userId: widget.residentId!,
                    userName: clientName,
                    userImage: residentImage,
                    roleLabel: 'Resident',
                  ),
                  icon: const Icon(Icons.reviews_outlined, size: 18),
                  label: const Text('View Resident Reputation & Feedback'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ============================================================
  // DETAIL ROW
  // ============================================================

  Widget detailRow(
    IconData icon,
    String title,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: 5,
      ),

      child: Row(
        children: [

          Icon(
            icon,
            color: Colors.blue,
            size: 22,
          ),

          const SizedBox(width: 12),

          Text(
            "$title:",
            style: const TextStyle(
              fontWeight: FontWeight.w600,
            ),
          ),

          const SizedBox(width: 8),

          Expanded(
            child: Text(
              value,

              textAlign: TextAlign.right,

              style: TextStyle(
                color: Colors.grey[700],
              ),
            ),
          ),
        ],
      ),
    );
  }
}