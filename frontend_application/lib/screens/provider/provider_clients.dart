import 'package:flutter/material.dart';

import 'provider_customers.dart';

/// Legacy alias forwarding to the real API-integrated [ProviderCustomersScreen].
class ProviderClients extends StatelessWidget {
  final String serviceType;
  final ProviderCustomersApiGet? apiGet;

  const ProviderClients({
    super.key,
    required this.serviceType,
    this.apiGet,
  });

  @override
  Widget build(BuildContext context) {
    return ProviderCustomersScreen(
      serviceType: serviceType,
      apiGet: apiGet,
    );
  }
}
