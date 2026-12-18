import 'package:flutter/material.dart';

import '../../models/resident_out_of_station_model.dart';
import 'resident_alternative.dart';

class ResidentOutOfStation extends StatefulWidget {
  const ResidentOutOfStation({super.key});

  @override
  State<ResidentOutOfStation> createState() =>
      _ResidentOutOfStationState();
}

class _ResidentOutOfStationState
    extends State<ResidentOutOfStation> {

  DateTime? fromDate;
  DateTime? toDate;

  String reason = 'Out of Station';

  // Dummy record for now
  ResidentOutOfStationModel? outOfStation;

  // Select date
  Future<void> selectDate(bool isFromDate) async {
    DateTime initialDate = DateTime.now();

    DateTime? selectedDate = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(
        const Duration(days: 365),
      ),
    );

    if (selectedDate == null) {
      return;
    }

    setState(() {
      if (isFromDate) {
        fromDate = selectedDate;

        // If To Date is before From Date, clear it
        if (toDate != null && toDate!.isBefore(fromDate!)) {
          toDate = null;
        }
      } else {
        toDate = selectedDate;
      }
    });
  }

  // Save Out of Station
  void saveOutOfStation() {

    if (fromDate == null || toDate == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please select From Date and To Date',
          ),
        ),
      );

      return;
    }

    setState(() {
      outOfStation = ResidentOutOfStationModel(
        fromDate: fromDate!,
        toDate: toDate!,
        reason: reason,
        status: 'Active',
      );
    });

    // After saving, open Alternative screen
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ResidentAlternative(
          fromDate: fromDate!,
          toDate: toDate!,
        ),
      ),
    );
  }

  String formatDate(DateTime? date) {

    if (date == null) {
      return 'Select Date';
    }

    return '${date.day}/${date.month}/${date.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(

      appBar: AppBar(
        title: const Text(
          'Out of Station',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: Colors.blue,
        centerTitle: true,
      ),

      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            const Text(
              'Out of Station',
              style: TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            const Text(
              'Select the days you will be away from home.',
              style: TextStyle(
                fontSize: 15,
                color: Colors.grey,
              ),
            ),

            const SizedBox(height: 30),

            // FROM DATE
            const Text(
              'From Date',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            InkWell(
              onTap: () {
                selectDate(true);
              },

              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(17),

                decoration: BoxDecoration(
                  border: Border.all(
                    color: Colors.grey,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),

                child: Row(
                  children: [

                    const Icon(
                      Icons.calendar_today,
                      color: Colors.blue,
                    ),

                    const SizedBox(width: 12),

                    Text(
                      formatDate(fromDate),
                      style: const TextStyle(
                        fontSize: 16,
                      ),
                    ),

                    const Spacer(),

                    const Icon(
                      Icons.arrow_drop_down,
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 25),

            // TO DATE
            const Text(
              'To Date',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            InkWell(
              onTap: () {

                if (fromDate == null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Please select From Date first',
                      ),
                    ),
                  );

                  return;
                }

                selectDate(false);
              },

              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(17),

                decoration: BoxDecoration(
                  border: Border.all(
                    color: Colors.grey,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),

                child: Row(
                  children: [

                    const Icon(
                      Icons.calendar_today,
                      color: Colors.blue,
                    ),

                    const SizedBox(width: 12),

                    Text(
                      formatDate(toDate),
                      style: const TextStyle(
                        fontSize: 16,
                      ),
                    ),

                    const Spacer(),

                    const Icon(
                      Icons.arrow_drop_down,
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 25),

            // REASON
            const Text(
              'Reason',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            DropdownButtonFormField<String>(
              initialValue: reason,

              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),

              items: const [
                DropdownMenuItem(
                  value: 'Out of Station',
                  child: Text('Out of Station'),
                ),
                DropdownMenuItem(
                  value: 'Emergency',
                  child: Text('Emergency'),
                ),
                DropdownMenuItem(
                  value: 'Travel',
                  child: Text('Travel'),
                ),
              ],

              onChanged: (value) {

                if (value != null) {
                  setState(() {
                    reason = value;
                  });
                }
              },
            ),

            const SizedBox(height: 35),

            // SAVE BUTTON
            SizedBox(
              width: double.infinity,
              height: 52,

              child: ElevatedButton(
                onPressed: saveOutOfStation,

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,

                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),

                child: const Text(
                  'Save Out of Station',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}