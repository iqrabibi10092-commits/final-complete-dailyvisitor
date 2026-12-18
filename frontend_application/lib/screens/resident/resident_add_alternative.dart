import 'package:flutter/material.dart';

import '../../models/resident_neighbor_model.dart';

class ResidentAddAlternative extends StatefulWidget {
  final String serviceName;
  final DateTime fromDate;
  final DateTime toDate;

  const ResidentAddAlternative({
    super.key,
    required this.serviceName,
    required this.fromDate,
    required this.toDate,
  });

  @override
  State<ResidentAddAlternative> createState() =>
      _ResidentAddAlternativeState();
}

class _ResidentAddAlternativeState
    extends State<ResidentAddAlternative> {

  final TextEditingController nameController =
      TextEditingController();

  final TextEditingController houseController =
      TextEditingController();

  final TextEditingController contactController =
      TextEditingController();

  final TextEditingController quantityController =
      TextEditingController();

  // Dummy model for now
  ResidentNeighborModel? neighbor;

  void sendRequest() {

    if (nameController.text.isEmpty ||
        houseController.text.isEmpty ||
        contactController.text.isEmpty ||
        quantityController.text.isEmpty) {

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please fill all fields',
          ),
        ),
      );

      return;
    }

    setState(() {

      neighbor = ResidentNeighborModel(
        serviceName: widget.serviceName,
        personName: nameController.text,
        houseNumber: houseController.text,
        contactNumber: contactController.text,
        quantity: quantityController.text,
        status: 'Pending',
      );

    });

    // For now just show success message
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Request sent to neighbor',
        ),
      ),
    );
  }

  @override
  void dispose() {
    nameController.dispose();
    houseController.dispose();
    contactController.dispose();
    quantityController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {

    return Scaffold(

      appBar: AppBar(
        title: const Text(
          'Add Neighbor',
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
              'Alternative Delivery',
              style: TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            const Text(
              'Add a neighbor who can receive your service.',
              style: TextStyle(
                fontSize: 15,
                color: Colors.grey,
              ),
            ),

            const SizedBox(height: 25),

            // Service
            const Text(
              'Service',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(15),

              decoration: BoxDecoration(
                border: Border.all(
                  color: Colors.grey,
                ),
                borderRadius: BorderRadius.circular(10),
              ),

              child: Text(
                widget.serviceName,
                style: const TextStyle(
                  fontSize: 16,
                ),
              ),
            ),

            const SizedBox(height: 20),

            // Date
            const Text(
              'Out of Station Dates',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(15),

              decoration: BoxDecoration(
                color: Colors.blue.shade50,
                borderRadius: BorderRadius.circular(10),
              ),

              child: Text(
                '${widget.fromDate.day}/${widget.fromDate.month}/${widget.fromDate.year}'
                ' - '
                '${widget.toDate.day}/${widget.toDate.month}/${widget.toDate.year}',
                style: const TextStyle(
                  fontSize: 16,
                ),
              ),
            ),

            const SizedBox(height: 25),

            // Name
            const Text(
              'Neighbor Name',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: nameController,

              decoration: InputDecoration(
                hintText: 'Enter neighbor name',

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // House
            const Text(
              'House Number / Address',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: houseController,

              decoration: InputDecoration(
                hintText: 'Enter house number or address',

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // Contact
            const Text(
              'Contact Number',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: contactController,

              keyboardType: TextInputType.phone,

              decoration: InputDecoration(
                hintText: 'Enter contact number',

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // Quantity
            const Text(
              'Quantity',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: quantityController,

              decoration: InputDecoration(
                hintText: 'Example: 2 Liters',

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),

            const SizedBox(height: 30),

            // Send request
            SizedBox(
              width: double.infinity,
              height: 52,

              child: ElevatedButton(
                onPressed: sendRequest,

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,

                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),

                child: const Text(
                  'Send Request to Neighbor',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),

            // Show status after request
            if (neighbor != null) ...[

              const SizedBox(height: 25),

              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(15),

                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(10),
                ),

                child: Row(
                  children: [

                    const Icon(
                      Icons.access_time,
                      color: Colors.orange,
                    ),

                    const SizedBox(width: 10),

                    Expanded(
                      child: Text(
                        'Request sent to ${neighbor!.personName}\n'
                        'Status: ${neighbor!.status}',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}