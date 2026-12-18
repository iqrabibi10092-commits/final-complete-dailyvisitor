import 'package:flutter/material.dart';

import '../../models/out_of_station_model.dart';

class OutOfStation extends StatefulWidget {
  const OutOfStation({super.key});

  @override
  State<OutOfStation> createState() => _OutOfStationState();
}

class _OutOfStationState extends State<OutOfStation> {
  // Controllers
  final TextEditingController nameController = TextEditingController();
  final TextEditingController contactController = TextEditingController();
  final TextEditingController informationController = TextEditingController();

  // Selected off days
  List<DateTime> selectedDays = [];

  // Alternative provider
  OutOfStationModel? alternative;

  @override
  void dispose() {
    nameController.dispose();
    contactController.dispose();
    informationController.dispose();

    super.dispose();
  }

  // =========================================================
  // SELECT DAYS
  // =========================================================

  Future<void> selectDays() async {
    DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (pickedDate == null) {
      return;
    }

    setState(() {
      bool alreadySelected = selectedDays.any(
        (day) =>
            day.year == pickedDate.year &&
            day.month == pickedDate.month &&
            day.day == pickedDate.day,
      );

      if (!alreadySelected) {
        selectedDays.add(pickedDate);
      }
    });
  }

  // =========================================================
  // REMOVE DAY
  // =========================================================

  void removeDay(int index) {
    setState(() {
      selectedDays.removeAt(index);
    });
  }

  // =========================================================
  // SAVE ALTERNATIVE
  // =========================================================

  void saveAlternative() {
    if (nameController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please enter alternative provider name")),
      );
      return;
    }

    if (contactController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please enter contact number")),
      );
      return;
    }

    if (selectedDays.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please select at least one off day")),
      );
      return;
    }

    final newAlternative = OutOfStationModel(
      alternativeName: nameController.text.trim(),
      contactNumber: contactController.text.trim(),
      information: informationController.text.trim(),
      offDays: List<DateTime>.from(selectedDays),
    );

    setState(() {
      alternative = newAlternative;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Alternative provider added successfully")),
    );
  }

  // =========================================================
  // EDIT ALTERNATIVE
  // =========================================================

  void editAlternative() {
    if (alternative == null) {
      return;
    }

    nameController.text = alternative!.alternativeName;
    contactController.text = alternative!.contactNumber;
    informationController.text = alternative!.information;

    setState(() {
      selectedDays.clear();
      selectedDays.addAll(alternative!.offDays);
    });
  }

  // =========================================================
  // DAY NAME
  // =========================================================

  String dayName(DateTime date) {
    const days = [
      "Monday",
      "Tuesday",
      "Wednesday",
      "Thursday",
      "Friday",
      "Saturday",
      "Sunday",
    ];

    return days[date.weekday - 1];
  }

  // =========================================================
  // CLEAR ALTERNATIVE
  // =========================================================

  void clearAlternative() {
    setState(() {
      alternative = null;

      nameController.clear();
      contactController.clear();
      informationController.clear();

      selectedDays.clear();
    });
  }

  // =========================================================
  // BUILD
  // =========================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],

      // =====================================================
      // APP BAR
      // =====================================================
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,

        title: const Text(
          "Out of Station",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),

      // =====================================================
      // BODY
      // =====================================================
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,

          children: [
            // =================================================
            // INFORMATION
            // =================================================

            const Text(
              "Service Break",
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            const Text(
              "Select the days when you will not be available.",
              style: TextStyle(color: Colors.grey),
            ),

            const SizedBox(height: 20),

            // =================================================
            // SELECT DAYS BUTTON
            // =================================================
            SizedBox(
              width: double.infinity,

              child: ElevatedButton.icon(
                onPressed: selectDays,

                icon: const Icon(Icons.calendar_month),

                label: const Text(
                  "Select Off Days",
                  style: TextStyle(fontSize: 16),
                ),

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.orange,
                  foregroundColor: Colors.white,

                  minimumSize: const Size(double.infinity, 50),
                ),
              ),
            ),

            const SizedBox(height: 15),

            // =================================================
            // SELECTED DAYS
            // =================================================
            if (selectedDays.isNotEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(15),

                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [
                      const Text(
                        "Selected Off Days",
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),

                      const SizedBox(height: 10),

                      ...selectedDays.asMap().entries.map((entry) {
                        final index = entry.key;
                        final day = entry.value;

                        return ListTile(
                          contentPadding: EdgeInsets.zero,

                          leading: const Icon(
                            Icons.event,
                            color: Colors.orange,
                          ),

                          title: Text(
                            dayName(day),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),

                          subtitle: Text("${day.day}/${day.month}/${day.year}"),

                          trailing: IconButton(
                            icon: const Icon(Icons.delete, color: Colors.red),

                            onPressed: () {
                              removeDay(index);
                            },
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),

            const SizedBox(height: 25),

            // =================================================
            // ALTERNATIVE PROVIDER
            // =================================================
            const Text(
              "Alternative Provider",
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            const Text(
              "Add another provider who can provide your service.",
              style: TextStyle(color: Colors.grey),
            ),

            const SizedBox(height: 15),

            // =================================================
            // PROVIDER NAME
            // =================================================
            TextField(
              controller: nameController,

              decoration: InputDecoration(
                labelText: "Alternative Provider Name",
                hintText: "Enter provider name",

                prefixIcon: const Icon(Icons.person),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 15),

            // =================================================
            // CONTACT NUMBER
            // =================================================
            TextField(
              controller: contactController,

              keyboardType: TextInputType.phone,

              decoration: InputDecoration(
                labelText: "Contact Number",
                hintText: "Enter contact number",

                prefixIcon: const Icon(Icons.phone),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 15),

            // =================================================
            // BASIC INFORMATION
            // =================================================
            TextField(
              controller: informationController,

              maxLines: 3,

              decoration: InputDecoration(
                labelText: "Basic Information",
                hintText: "Enter any basic information",

                prefixIcon: const Icon(Icons.info_outline),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // =================================================
            // ADD / SAVE BUTTON
            // =================================================
            SizedBox(
              width: double.infinity,

              child: ElevatedButton.icon(
                onPressed: saveAlternative,

                icon: const Icon(Icons.person_add),

                label: Text(
                  alternative == null
                      ? "Add Alternative"
                      : "Update Alternative",
                ),

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,

                  minimumSize: const Size(double.infinity, 50),
                ),
              ),
            ),

            const SizedBox(height: 25),

            // =================================================
            // ALTERNATIVE DETAILS
            // =================================================
            if (alternative != null)
              Card(
                elevation: 3,

                child: Padding(
                  padding: const EdgeInsets.all(18),

                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.verified_user,
                            color: Colors.green,
                            size: 30,
                          ),

                          const SizedBox(width: 10),

                          const Expanded(
                            child: Text(
                              "Alternative Provider",
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),

                          IconButton(
                            onPressed: editAlternative,

                            icon: const Icon(Icons.edit, color: Colors.blue),
                          ),
                        ],
                      ),

                      const Divider(),

                      const SizedBox(height: 10),

                      // NAME
                      Row(
                        children: [
                          const Icon(Icons.person, color: Colors.blue),

                          const SizedBox(width: 10),

                          Expanded(
                            child: Text(
                              alternative!.alternativeName,

                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 12),

                      // CONTACT
                      Row(
                        children: [
                          const Icon(Icons.phone, color: Colors.blue),

                          const SizedBox(width: 10),

                          Expanded(
                            child: Text(
                              alternative!.contactNumber,

                              style: const TextStyle(fontSize: 16),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 12),

                      // INFORMATION
                      if (alternative!.information.isNotEmpty)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,

                          children: [
                            const Icon(Icons.info_outline, color: Colors.blue),

                            const SizedBox(width: 10),

                            Expanded(
                              child: Text(
                                alternative!.information,

                                style: const TextStyle(fontSize: 15),
                              ),
                            ),
                          ],
                        ),

                      const SizedBox(height: 15),

                      const Text(
                        "Off Days",
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),

                      const SizedBox(height: 8),

                      // OFF DAYS
                      ...alternative!.offDays.map((day) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 5),

                          child: Text(
                            "• ${dayName(day)} - "
                            "${day.day}/${day.month}/${day.year}",
                          ),
                        );
                      }),

                      const SizedBox(height: 15),

                      // REMOVE BUTTON
                      SizedBox(
                        width: double.infinity,

                        child: OutlinedButton.icon(
                          onPressed: clearAlternative,

                          icon: const Icon(
                            Icons.delete_outline,
                            color: Colors.red,
                          ),

                          label: const Text("Remove Alternative"),

                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            const SizedBox(height: 20),

            // =================================================
            // DONE BUTTON
            // =================================================
            if (alternative != null)
              SizedBox(
                width: double.infinity,

                child: ElevatedButton(
                  onPressed: () {
                    // Send the data back to My Visits
                    Navigator.pop(context, alternative);
                  },

                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white,

                    minimumSize: const Size(double.infinity, 50),
                  ),

                  child: const Text(
                    "Done",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
