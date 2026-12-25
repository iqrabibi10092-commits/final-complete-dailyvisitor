import 'edit_service_screen.dart';
import 'package:flutter/material.dart';

import '../../services/api_service.dart';
import '../../services/global.dart';
import '../../services/service_schedule_helper.dart';
import '../../widgets/profile_avatar.dart';
import '../common/out_of_station_screen.dart';
import 'resident_add_service.dart';
import 'resident_price_revisions_screen.dart';
import 'resident_service_details.dart';

typedef ResidentServicesApiGet = Future<dynamic> Function(String endpoint);

class ResidentServices extends StatefulWidget {
  final ResidentServicesApiGet? apiGet;

  const ResidentServices({super.key, this.apiGet});

  @override
  State<ResidentServices> createState() => _ResidentServicesState();
}

class _ResidentServicesState extends State<ResidentServices> {
  final List<Map<String, dynamic>> services = [];
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    loadServices();
  }

  Future<void> loadServices() async {
    final resident = currentUser;
    if (resident == null) {
      setState(() => isLoading = false);
      return;
    }

    try {
      final result = await (widget.apiGet ?? ApiService.get)(
        '/api/resident/services/${resident.userId}',
      );
      final data = result['services'];
      if (data is! List) {
        throw Exception('Resident services were not returned by the server.');
      }
      if (!mounted) return;
      setState(() {
        services
          ..clear()
          ..addAll(
            data.whereType<Map>().map(
              (item) => Map<String, dynamic>.from(item),
            ),
          );
        isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => isLoading = false);
      _showMessage('Could not load services: $error');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _buildSectionHeader(String title, int count, Color accentColor) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 12, 2, 10),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 18,
            decoration: BoxDecoration(
              color: accentColor,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: accentColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: accentColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOrganizedServicesList() {
    final activeList = <Map<String, dynamic>>[];
    final pendingUnsubscribeList = <Map<String, dynamic>>[];
    final endedList = <Map<String, dynamic>>[];

    for (final s in services) {
      final st = ServiceScheduleHelper.normalizeStatus(s['status']);
      final termStatus = (s['termination_request'] is Map)
          ? (s['termination_request']['status'] ?? '').toString().trim()
          : '';
      if (st == 'Paused' || termStatus == 'Pending') {
        pendingUnsubscribeList.add(s);
      } else if (st == 'Ended' ||
          st == 'Expired' ||
          st == 'Rejected' ||
          st == 'Cancelled' ||
          s['is_ended'] == true ||
          s['is_expired'] == true ||
          s['provider_is_active'] == false) {
        endedList.add(s);
      } else {
        activeList.add(s);
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          child: ListTile(
            dense: true,
            leading: Icon(
              Icons.local_offer_outlined,
              size: 22,
              color: Colors.blue.shade700,
            ),
            title: const Text(
              'Price Revisions',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
            ),
            subtitle: const Text(
              'View upcoming and applied price updates',
              style: TextStyle(fontSize: 11.5),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const ResidentPriceRevisionsScreen(),
                ),
              );
            },
          ),
        ),
        _buildSectionHeader(
          'Active Services',
          activeList.length,
          const Color(0xFF15803D),
        ),
        if (activeList.isEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Text(
              'No active subscriptions.',
              style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
            ),
          )
        else
          ...activeList.map(_buildRedesignedServiceCard),
        if (pendingUnsubscribeList.isNotEmpty) ...[
          _buildSectionHeader(
            'Pending Unsubscribe Requests',
            pendingUnsubscribeList.length,
            const Color(0xFFB45309),
          ),
          ...pendingUnsubscribeList.map(_buildRedesignedServiceCard),
        ],
        _buildSectionHeader(
          'Ended / Unsubscribed Services',
          endedList.length,
          const Color(0xFF475569),
        ),
        if (endedList.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Text(
              'No ended or unsubscribed services.',
              style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
            ),
          )
        else
          ...endedList.map(_buildRedesignedServiceCard),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text(
          'My Services',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: () async {
                  final created = await Navigator.push<bool>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ResidentAddService(),
                    ),
                  );
                  if (created == true) loadServices();
                },
                icon: const Icon(Icons.add_circle_outline_rounded, color: Colors.white),
                label: const Text(
                  'Add New Service',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  elevation: 1,
                ),
              ),
            ),
          ),
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : services.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24.0),
                      child: Text(
                        'No subscribed services yet. Add a service to find a provider; it will appear here after the provider accepts.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey, fontSize: 15),
                      ),
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: loadServices,
                    child: _buildOrganizedServicesList(),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRedesignedServiceCard(Map<String, dynamic> service) {
    final status = ServiceScheduleHelper.normalizeStatus(service['status']);
    final serviceName = service['service_name']?.toString() ?? 'Service';
    final subserviceName = service['subservice_name']?.toString() ?? '';
    final providerName = service['provider_name']?.toString() ?? 'Provider';

    final themeColor = ServiceScheduleHelper.getServiceColor(serviceName);
    final iconData = ServiceScheduleHelper.getServiceIcon(serviceName);
    final isShared = service['is_shared_service'] == true ||
        service['request_kind']?.toString().toLowerCase() == 'shared';

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 1.2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: status == 'Paused'
              ? Colors.amber.shade300
              : Colors.grey.shade200,
        ),
      ),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Clean Main Card: Service Name, Provider Name & Basic Status
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: themeColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(iconData, color: themeColor, size: 26),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        serviceName,
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      if (subserviceName.isNotEmpty && subserviceName != serviceName)
                        Text(
                          subserviceName,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          ProfileAvatar(
                            imageUrl: service['provider_image']?.toString(),
                            name: providerName,
                            radius: 10,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Provider: $providerName',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade700,
                                fontWeight: FontWeight.w500,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _statusBadge(status),
              ],
            ),

            if (isShared)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFE0F2F1),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF80CBC4)),
                ),
                child: Text(
                  (service['shared_by_name'] ?? '').toString().trim().isNotEmpty
                      ? 'Shared Service • From ${service['shared_by_name']}'
                      : 'Shared Service',
                  style: const TextStyle(
                    color: Color(0xFF00695C),
                    fontWeight: FontWeight.w600,
                    fontSize: 12,
                  ),
                ),
              ),

            if (service['active_temporary_pause'] is Map) ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.pause_circle_outline,
                        size: 16, color: Color(0xFFB45309)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        service['is_temporarily_paused_today'] == true
                            ? 'Temporarily Paused: ${(service['active_temporary_pause']['from_date'] ?? '')} to ${(service['active_temporary_pause']['to_date'] ?? '')}'
                            : 'Scheduled Pause: ${(service['active_temporary_pause']['from_date'] ?? '')} to ${(service['active_temporary_pause']['to_date'] ?? '')}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF92400E),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final changed = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const OutOfStationScreen(
                              role: 'RESIDENT',
                              openResumeSection: true,
                            ),
                          ),
                        );
                        if (changed == true) {
                          await loadServices();
                        }
                      },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text(
                        'Resume',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            if (service['termination_request'] is Map)
              _buildTerminationBanner(
                Map<String, dynamic>.from(service['termination_request'] as Map),
                status,
              ),

            const SizedBox(height: 12),

            // ACTIONS: Details and Edit only (Extra removed from My Services)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ResidentServiceDetails(
                            serviceName: service['service_name']?.toString() ?? 'Service',
                            serviceData: service,
                            showExtraSection: false,
                          ),
                        ),
                      );
                      if (mounted) loadServices();
                    },
                    icon: const Icon(Icons.info_outline_rounded, size: 16),
                    label: const Text('Details', style: TextStyle(fontSize: 12)),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      foregroundColor: Colors.blue.shade700,
                      side: BorderSide(color: Colors.blue.shade300),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
                if (!isShared &&
                    status != 'Paused' &&
                    status != 'Ended' &&
                    status != 'Rejected' &&
                    status != 'Cancelled') ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final updated = await Navigator.push<bool>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => EditServiceScreen(service: service),
                          ),
                        );
                        if (updated == true) loadServices();
                      },
                      icon: const Icon(Icons.edit_note, size: 16),
                      label: const Text('Edit', style: TextStyle(fontSize: 12)),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                        foregroundColor: Colors.indigo.shade700,
                        side: BorderSide(color: Colors.indigo.shade300),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTerminationBanner(
    Map<String, dynamic> term,
    String serviceStatus,
  ) {
    final tStatus = (term['status'] ?? '').toString().trim();
    final reason = (term['reason'] ?? '').toString().trim();
    final initiatorRole = (term['initiator_role'] ?? '').toString().trim();

    if (tStatus == 'Pending' || serviceStatus == 'Paused') {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFBEB),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFFDE68A)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.pause_circle_outline, size: 16, color: Color(0xFFB45309)),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    initiatorRole == 'PROVIDER'
                        ? 'Paused • Provider Requested Unsubscribe (Pending)'
                        : 'Paused • Unsubscribe Request Pending',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF92400E),
                    ),
                  ),
                ),
              ],
            ),
            if (reason.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Reason: $reason',
                style: const TextStyle(fontSize: 12, color: Color(0xFF78350F)),
              ),
            ],
          ],
        ),
      );
    }

    if (tStatus == 'Approved' || serviceStatus == 'Ended') {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFFFEF2F2),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFFECACA)),
        ),
        child: Row(
          children: [
            const Icon(Icons.stop_circle_outlined, size: 16, color: Color(0xFFB91C1C)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                reason.isNotEmpty
                    ? 'Subscription Ended • Reason: $reason'
                    : 'Subscription Ended',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF991B1B),
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (tStatus == 'Rejected') {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFFF0FDF4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFBBF7D0)),
        ),
        child: const Row(
          children: [
            Icon(Icons.play_circle_outline, size: 16, color: Color(0xFF15803D)),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                'Unsubscribe Request Rejected • Subscription Resumed',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF166534),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _statusBadge(String status) {
    Color bg;
    Color text;
    if (status == 'Active') {
      bg = const Color(0xFFDCFCE7);
      text = const Color(0xFF15803D);
    } else if (status == 'Paused') {
      bg = const Color(0xFFFEF3C7);
      text = const Color(0xFFB45309);
    } else if (status == 'Ended') {
      bg = const Color(0xFFF1F5F9);
      text = const Color(0xFF475569);
    } else if (status == 'Rejected' || status == 'Cancelled') {
      bg = const Color(0xFFFEE2E2);
      text = const Color(0xFFB91C1C);
    } else {
      bg = const Color(0xFFFEF3C7);
      text = const Color(0xFFB45309);
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status,
        style: TextStyle(
          color: text,
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}
