import 'package:flutter/material.dart';

import 'resident_add_alternative.dart';

class ResidentAlternative extends StatefulWidget {
  final DateTime fromDate;
  final DateTime toDate;

  const ResidentAlternative({
    super.key,
    required this.fromDate,
    required this.toDate,
  });

  @override
  State<ResidentAlternative> createState() => _ResidentAlternativeState();
}

class _ResidentAlternativeState extends State<ResidentAlternative> {
  String selectedService = 'Milk';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Alternative Service',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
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
              'Alternative',
              style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            const Text(
              'Add a neighbor to receive your service while you are away.',
              style: TextStyle(fontSize: 15, color: Colors.grey),
            ),

            const SizedBox(height: 25),

            // Out of station dates
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(15),

              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(10),
              ),

              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,

                children: [
                  const Text(
                    'Out of Station Period',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 8),

                  Text(
                    '${widget.fromDate.day}/${widget.fromDate.month}/${widget.fromDate.year}'
                    '  -  '
                    '${widget.toDate.day}/${widget.toDate.month}/${widget.toDate.year}',
                    style: const TextStyle(fontSize: 16),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 25),

            // Select service
            const Text(
              'Select Service',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            DropdownButtonFormField<String>(
              initialValue: selectedService,

              decoration: InputDecoration(
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),

              items: const [
                DropdownMenuItem(value: 'Milk', child: Text('Milk')),

                DropdownMenuItem(value: 'Garbage', child: Text('Garbage')),

                DropdownMenuItem(value: 'News', child: Text('News')),
              ],

              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    selectedService = value;
                  });
                }
              },
            ),

            const SizedBox(height: 30),

            // Add neighbor button
            SizedBox(
              width: double.infinity,
              height: 52,

              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => ResidentAddAlternative(
                        serviceName: selectedService,
                        fromDate: widget.fromDate,
                        toDate: widget.toDate,
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.person_add, color: Colors.white),

                label: const Text(
                  'Add Neighbor / Alternative',
                  style: TextStyle(color: Colors.white, fontSize: 17),
                ),

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,

                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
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
