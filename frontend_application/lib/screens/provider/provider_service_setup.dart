import 'package:flutter/material.dart';

import '/models/provider_service_setup_model.dart';
import 'provider_dashboard.dart';

class ProviderServiceSetup extends StatefulWidget {
  const ProviderServiceSetup({super.key});

  @override
  State<ProviderServiceSetup> createState() => _ProviderServiceSetupState();
}

class _ProviderServiceSetupState extends State<ProviderServiceSetup> {
  // Selected main service
  String? selectedService;

  // Three main provider services
  final List<String> services = ["Milkman", "Garbage Collector", "Newspaper"];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],

      appBar: AppBar(
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
        automaticallyImplyLeading: false,

        title: const Text(
          "Set Up Your Service",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),

      body: Padding(
        padding: const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,

          children: [
            const SizedBox(height: 30),

            const Text(
              "Welcome, Provider!",
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 10),

            Text(
              "Choose the main service you want to provide.",
              style: TextStyle(fontSize: 16, color: Colors.grey[700]),
            ),

            const SizedBox(height: 35),

            const Text(
              "Main Service",
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 10),

            // Service dropdown
            DropdownButtonFormField<String>(
              value: selectedService,

              decoration: InputDecoration(
                hintText: "Choose your service",

                prefixIcon: const Icon(
                  Icons.home_repair_service,
                  color: Colors.blue,
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),

                filled: true,
                fillColor: Colors.white,
              ),

              items: services.map((service) {
                return DropdownMenuItem<String>(
                  value: service,
                  child: Text(service),
                );
              }).toList(),

              onChanged: (value) {
                setState(() {
                  selectedService = value;
                });
              },
            ),

            const SizedBox(height: 30),

            // Continue button
            SizedBox(
              width: double.infinity,
              height: 52,

              child: ElevatedButton(
                onPressed: selectedService == null
                    ? null
                    : () {
                        // Create model
                        final serviceSetup = ProviderServiceSetupModel(
                          serviceType: selectedService!,
                        );

                        // Open provider dashboard
                        Navigator.pushReplacement(
                          context,
                          MaterialPageRoute(
                            builder: (context) => ProviderDashboard(
                              serviceType: serviceSetup.serviceType, providerName: '',
                            ),
                          ),
                        );
                      },

                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,

                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),

                child: const Text(
                  "Continue",
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
