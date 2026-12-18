import 'dart:async';
import 'package:flutter/material.dart';
import 'local_backend/db_manager.dart';
import 'local_backend/api_router.dart';
import 'local_backend/features/attendance_tracking_feature.dart';
import 'screens/login_screen.dart';
import 'services/app_clock_service.dart';
import 'services/offline_map_service.dart';

Future<void> _initializeAppServices() async {
  final db = await LocalDatabaseManager.instance.getDatabase();
  // Safely process any expired 24h delivery confirmations immediately on startup
  try {
    AttendanceService.processExpiredConfirmations(db);
  } catch (_) {}
  LocalBackendRouter.instance.startAutoConfirmTimer();
  // Automatically initialize preloaded Punjab offline MBTiles in app-private storage
  unawaited(OfflineMapService.instance.ensureInitialized());
  // Initialize and keep shared App Date & Time synchronized
  unawaited(AppClockService.instance.fetchFromServer());
  AppClockService.instance.startAutoSync();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await _initializeAppServices();
    runApp(const MyApp());
  } catch (e) {
    runApp(_DatabaseStartupErrorApp(initialError: e.toString()));
  }
}

class _DatabaseStartupErrorApp extends StatefulWidget {
  final String initialError;
  const _DatabaseStartupErrorApp({required this.initialError});

  @override
  State<_DatabaseStartupErrorApp> createState() =>
      _DatabaseStartupErrorAppState();
}

class _DatabaseStartupErrorAppState extends State<_DatabaseStartupErrorApp> {
  late String _error = widget.initialError;
  bool _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    try {
      await _initializeAppServices();
      if (!mounted) return;
      runApp(const MyApp());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _retrying = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.storage_rounded,
                      size: 48,
                      color: Colors.red,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Database Initialization Failed',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Daily Visitor could not open its persistent local SQLite database. To protect your data, it did not switch to temporary memory storage.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: Colors.black87),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _error,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.redAccent,
                      ),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: _retrying ? null : _retry,
                      icon: _retrying
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh),
                      label: Text(_retrying ? 'Retrying...' : 'Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,

      // First screen when app starts
      home: const LoginScreen(),
    );
  }
}

// import 'package:flutter/material.dart';

// import 'screens/provider/provider_service_setup.dart';

// void main() {
//   runApp(const MyApp());
// }

// class MyApp extends StatelessWidget {
//   const MyApp({super.key});

//   @override
//   Widget build(BuildContext context) {
//     return MaterialApp(
//       debugShowCheckedModeBanner: false,

//       // First screen when app starts
//       home: const ProviderServiceSetup(),
//     );
//   }
// }

// import 'package:flutter/material.dart';

// import 'screens/login_screen.dart';

// void main() {
//   runApp(const DailyVisitorApp());
// }

// class DailyVisitorApp extends StatelessWidget {
//   const DailyVisitorApp({super.key});

//   @override
//   Widget build(BuildContext context) {
//     return MaterialApp(
//       debugShowCheckedModeBanner: false,

//       title: "Daily Visitor",

//       theme: ThemeData(
//         primaryColor: const Color(0xFF2196F3),
//         colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
//       ),

//       home: LoginScreen(),
//     );
//   }
// }
