import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/global.dart';

class ProviderShiftSettings extends StatefulWidget {
  const ProviderShiftSettings({super.key});

  @override
  State<ProviderShiftSettings> createState() => _ProviderShiftSettingsState();
}

class _ProviderShiftSettingsState extends State<ProviderShiftSettings> {
  // ============================================================
  // SHIFT DATA
  // ============================================================

  final List<Map<String, dynamic>> shifts = [];

  bool isLoading = true;
  bool isUpdating = false;

  // ============================================================
  // LOAD SHIFTS
  // ============================================================

  @override
  void initState() {
    super.initState();
    loadShifts();
  }

  Future<void> loadShifts() async {
    try {
      if (currentUser == null) {
        return;
      }

      final userId = currentUser!.userId;

      final result = await ApiService.get("/api/provider/shifts/$userId");

      final data = result["shifts"];

      if (data == null || data is! List) {
        setState(() {
          isLoading = false;
        });
        return;
      }

      final List<Map<String, dynamic>> loadedShifts = [];

      for (final shift in data) {
        loadedShifts.add({
          "shift_id": shift["shift_id"],
          "label":
              shift["label"]?.toString() ?? shift["title"]?.toString() ?? "",
          "from_time": shift["from_time"]?.toString() ?? "",
          "to_time": shift["to_time"]?.toString() ?? "",
        });
      }

      if (!mounted) return;

      setState(() {
        shifts.clear();
        shifts.addAll(loadedShifts);
        isLoading = false;
      });
    } catch (e) {
      debugPrint("LOAD SHIFTS ERROR: $e");

      if (!mounted) return;

      setState(() {
        isLoading = false;
      });

      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text("Could not load shifts: $e")));
    }
  }

  // ============================================================
  // SELECT TIME
  // ============================================================

  Future<void> selectTime(int index, bool isFromTime) async {
    String currentTime = isFromTime
        ? shifts[index]["from_time"]
        : shifts[index]["to_time"];

    TimeOfDay initialTime = parseTime(currentTime);

    final TimeOfDay? selectedTime = await showTimePicker(
      context: context,
      initialTime: initialTime,
    );

    if (selectedTime == null) {
      return;
    }

    final String formattedTime = formatTime(selectedTime);

    setState(() {
      if (isFromTime) {
        shifts[index]["from_time"] = formattedTime;
      } else {
        shifts[index]["to_time"] = formattedTime;
      }
    });
  }

  // ============================================================
  // PARSE TIME
  // ============================================================

  TimeOfDay parseTime(String time) {
    try {
      final parts = time.split(":");

      return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
    } catch (e) {
      return const TimeOfDay(hour: 8, minute: 0);
    }
  }

  // ============================================================
  // FORMAT TIME
  // ============================================================

  String formatTime(TimeOfDay time) {
    final hour = time.hour.toString().padLeft(2, "0");
    final minute = time.minute.toString().padLeft(2, "0");

    return "$hour:$minute";
  }

  // ============================================================
  // UPDATE SHIFTS
  // ============================================================

  Future<void> updateShifts() async {
    try {
      if (currentUser == null) {
        return;
      }

      if (shifts.isEmpty) {
        _showMessage("No shifts available.");
        return;
      }

      setState(() {
        isUpdating = true;
      });

      final userId = currentUser!.userId;

      final List<Map<String, dynamic>> shiftData = [];

      for (final shift in shifts) {
        shiftData.add({
          "shift_id": shift["shift_id"],
          "from_time": shift["from_time"],
          "to_time": shift["to_time"],
        });
      }

      final result = await ApiService.post(
        "/api/provider/shifts/$userId",
        body: {"shifts": shiftData},
      );

      if (!mounted) return;

      setState(() {
        isUpdating = false;
      });

      _showMessage(
        result["message"]?.toString() ?? "Shifts updated successfully.",
      );
    } catch (e) {
      if (!mounted) return;

      setState(() {
        isUpdating = false;
      });

      debugPrint("UPDATE SHIFTS ERROR: $e");

      _showMessage("Could not update shifts: $e");
    }
  }

  // ============================================================
  // MESSAGE
  // ============================================================

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // ============================================================
  // SHIFT CARD
  // ============================================================

  Widget shiftCard(int index) {
    final shift = shifts[index];

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // SHIFT TITLE
            Text(
              shift["label"],
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 18),

            // FROM TIME
            const Text(
              "From Time",
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 6),

            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () {
                  selectTime(index, true);
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  alignment: Alignment.centerLeft,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      shift["from_time"],
                      style: const TextStyle(fontSize: 16),
                    ),
                    const Icon(Icons.access_time),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 14),

            // TO TIME
            const Text(
              "To Time",
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 6),

            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () {
                  selectTime(index, false);
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  alignment: Alignment.centerLeft,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      shift["to_time"],
                      style: const TextStyle(fontSize: 16),
                    ),
                    const Icon(Icons.access_time),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],

      appBar: AppBar(
        title: const Text(
          "Shift Settings",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
      ),

      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : shifts.isEmpty
          ? const Center(
              child: Text("No shifts found.", style: TextStyle(fontSize: 16)),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "Provider Shifts",
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 5),

                  const Text(
                    "Update your available shift timings.",
                    style: TextStyle(color: Colors.grey),
                  ),

                  const SizedBox(height: 20),

                  // SHIFTS
                  ...List.generate(shifts.length, (index) {
                    return shiftCard(index);
                  }),

                  const SizedBox(height: 10),

                  // UPDATE BUTTON
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed: isUpdating ? null : updateShifts,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: isUpdating
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Text(
                              "Update Shifts",
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ),

                  const SizedBox(height: 30),
                ],
              ),
            ),
    );
  }
}
