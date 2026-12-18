import 'package:flutter/material.dart';

import '../../models/provider_schedule_model.dart';

class ProviderSchedule extends StatelessWidget {
  const ProviderSchedule({super.key});

  // Temporary schedule data for UI testing.
  // Later this data will come from API/database.
  final List<ProviderScheduleModel> schedule = const [
    ProviderScheduleModel(
      day: "Monday",
      date: "25 Sep",
      time: "6:00 AM",
      clientName: "Fahad",
      houseName: "Fahad's House",
      service: "Milk",
      quantity: "2 Liters",
      distance: "2.5 KM",
      status: "Scheduled",
    ),

    ProviderScheduleModel(
      day: "Monday",
      date: "25 Sep",
      time: "7:00 AM",
      clientName: "Ahmed",
      houseName: "Ahmed's House",
      service: "Milk",
      quantity: "1 Liter",
      distance: "3.2 KM",
      status: "Scheduled",
    ),

    ProviderScheduleModel(
      day: "Tuesday",
      date: "26 Sep",
      time: "6:30 AM",
      clientName: "Sara",
      houseName: "Sara's House",
      service: "Milk",
      quantity: "2 Liters",
      distance: "4.1 KM",
      status: "Scheduled",
    ),

    ProviderScheduleModel(
      day: "Wednesday",
      date: "27 Sep",
      time: "7:00 AM",
      clientName: "Usman",
      houseName: "Usman's House",
      service: "Milk",
      quantity: "1 Liter",
      distance: "3.8 KM",
      status: "Scheduled",
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],

      // =====================================
      // APP BAR
      // =====================================
      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,

        title: const Text(
          "Schedule",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),

        actions: [
          IconButton(
            onPressed: () {
              // Calendar function will be added later.
            },
            icon: const Icon(Icons.calendar_month, size: 27),
          ),
        ],
      ),

      // =====================================
      // BODY
      // =====================================
      body: ListView.builder(
        padding: const EdgeInsets.all(20),
        itemCount: schedule.length,

        itemBuilder: (context, index) {
          final item = schedule[index];

          return Card(
            margin: const EdgeInsets.only(bottom: 15),
            elevation: 2,

            child: Padding(
              padding: const EdgeInsets.all(15),

              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,

                children: [
                  // =================================
                  // DAY AND DATE
                  // =================================

                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),

                        decoration: BoxDecoration(
                          color: Colors.blue[50],
                          borderRadius: BorderRadius.circular(10),
                        ),

                        child: const Icon(
                          Icons.calendar_today,
                          color: Colors.blue,
                          size: 25,
                        ),
                      ),

                      const SizedBox(width: 12),

                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,

                        children: [
                          Text(
                            item.day,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                            ),
                          ),

                          const SizedBox(height: 3),

                          Text(
                            item.date,
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey[700],
                            ),
                          ),
                        ],
                      ),

                      const Spacer(),

                      // Status
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),

                        decoration: BoxDecoration(
                          color: Colors.green[50],
                          borderRadius: BorderRadius.circular(20),
                        ),

                        child: Text(
                          item.status,
                          style: TextStyle(
                            color: Colors.green[700],
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 15),

                  const Divider(),

                  const SizedBox(height: 10),

                  // =================================
                  // TIME
                  // =================================
                  Row(
                    children: [
                      const Icon(
                        Icons.access_time,
                        color: Colors.blue,
                        size: 21,
                      ),

                      const SizedBox(width: 8),

                      Text(
                        item.time,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // =================================
                  // CLIENT
                  // =================================
                  Row(
                    children: [
                      const Icon(Icons.person, color: Colors.blue, size: 21),

                      const SizedBox(width: 8),

                      Text(
                        item.clientName,
                        style: const TextStyle(fontSize: 15),
                      ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // =================================
                  // HOUSE
                  // =================================
                  Row(
                    children: [
                      const Icon(Icons.home, color: Colors.blue, size: 21),

                      const SizedBox(width: 8),

                      Text(
                        item.houseName,
                        style: const TextStyle(fontSize: 15),
                      ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // =================================
                  // SERVICE
                  // =================================
                  Row(
                    children: [
                      const Icon(
                        Icons.miscellaneous_services,
                        color: Colors.blue,
                        size: 21,
                      ),

                      const SizedBox(width: 8),

                      Text(
                        "${item.service} - ${item.quantity}",
                        style: const TextStyle(fontSize: 15),
                      ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // =================================
                  // DISTANCE
                  // =================================
                  Row(
                    children: [
                      const Icon(
                        Icons.directions,
                        color: Colors.blue,
                        size: 21,
                      ),

                      const SizedBox(width: 8),

                      Text(
                        "Distance: ${item.distance}",
                        style: TextStyle(fontSize: 15, color: Colors.grey[700]),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
  