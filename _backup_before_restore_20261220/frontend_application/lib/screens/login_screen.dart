import 'package:flutter/material.dart';
import 'package:frontend_application/screens/admin/admin_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';

import 'signup_screen.dart';
import '../models/user_model.dart';
import '../services/ad_feature_config.dart';
import '../services/api_service.dart';
import '../services/global.dart';
import '../services/provider_tracking_service.dart';

import 'common/location_picker_view.dart';
import 'resident/resident_location.dart';
import 'provider/provider_location.dart';

class LoginScreen extends StatefulWidget {
  final ApiGetFn? apiGet;
  final ApiPutFn? apiPut;
  final PlaceSearchFn? searchPlaces;
  final ReverseGeocodeFn? reverseGeocode;
  final bool enableTracking;

  const LoginScreen({
    super.key,
    this.apiGet,
    this.apiPut,
    this.searchPlaces,
    this.reverseGeocode,
    this.enableTracking = true,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController emailController = TextEditingController();
  final TextEditingController passwordController = TextEditingController();

  bool showPassword = false;

  bool? _parseHasSavedFlag(dynamic raw) {
    if (raw == null) return null;
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final text = raw.toString().trim().toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
    return null;
  }

  Future<bool> _resolveHasSavedLocation({
    required ApiGetFn getter,
    required bool isResident,
    required dynamic loginResult,
  }) async {
    final fromResult = loginResult is Map
        ? _parseHasSavedFlag(loginResult['has_saved_location'])
        : null;
    final fromUser = currentUser?.hasSavedLocation;
    final explicitFlag = fromResult ?? fromUser;
    if (explicitFlag != null) {
      return explicitFlag;
    }

    final userId = currentUser?.userId;
    if (userId == null) return false;

    final locationEndpoint = isResident
        ? '/api/resident/location/$userId'
        : '/api/provider/location/$userId';
    try {
      final locResult = await getter(locationEndpoint);
      if (locResult is Map && locResult['location'] is Map) {
        final loc = locResult['location'] as Map;
        return loc['latitude'] != null && loc['longitude'] != null;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Widget _buildRoleDashboard(bool isResident) {
    return isResident
        ? ResidentDashboard(apiGet: widget.apiGet)
        : ProviderDashboard(
            providerName: "",
            serviceType: currentUser?.serviceName ?? "",
            apiGet: widget.apiGet,
            visitsApiGet: widget.apiGet,
            notificationsApiGet: widget.apiGet,
          );
  }

  Widget _buildFirstTimeMapScreen(bool isResident) {
    Future<void> handleLocationSaved(BuildContext ctx) async {
      if (!ctx.mounted) return;
      currentUser?.hasSavedLocation = true;
      Navigator.of(ctx).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => _buildRoleDashboard(isResident)),
        (route) => false,
      );
    }

    return isResident
        ? ResidentLocation(
            apiGet: widget.apiGet,
            apiPut: widget.apiPut,
            searchPlaces: widget.searchPlaces,
            reverseGeocode: widget.reverseGeocode,
            onLocationSaved: handleLocationSaved,
          )
        : ProviderLocation(
            apiGet: widget.apiGet,
            apiPut: widget.apiPut,
            searchPlaces: widget.searchPlaces,
            reverseGeocode: widget.reverseGeocode,
            onLocationSaved: handleLocationSaved,
          );
  }

  Future<void> loginUser() async {
    try {
      final getter = widget.apiGet ?? ApiService.get;
      final result = await getter(
        "/api/auth/login_user",
        queryParameters: {
          "user_email": emailController.text.trim(),
          "user_password": passwordController.text.trim(),
        },
      );

      // Get user object from API response
      currentUser = UserModel.fromJson(result["user"]);

      final roleUpper = (currentUser?.role ?? "").toUpperCase();

      // If logged in as Provider, automatically start background tracking (non-blocking)
      if (widget.enableTracking) {
        if (roleUpper == "PROVIDER" && currentUser?.userId != null) {
          ProviderTrackingService.instance
              .startTrackingForProvider(currentUser!.userId!);
        } else {
          ProviderTrackingService.instance.stopTracking();
        }
      }

      if (roleUpper == "ADMIN") {
        if (!isAdsFeatureEnabled) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                "Admin and Advertisement features are currently disabled.",
              ),
            ),
          );
          return;
        }
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => AdminDashboard(
              apiGet: widget.apiGet != null
                  ? (e, {queryParameters, headers}) =>
                      widget.apiGet!(e, queryParameters: queryParameters)
                  : null,
              apiPut: widget.apiPut != null
                  ? (e, {body, headers}) => widget.apiPut!(e, body: body)
                  : null,
            ),
          ),
        );
        return;
      }

      final isResident = roleUpper == "RESIDENT";
      final hasSavedLocation = await _resolveHasSavedLocation(
        getter: getter,
        isResident: isResident,
        loginResult: result,
      );

      if (!mounted) return;

      // Only redirect to Map on first-time login when no location has ever been saved.
      // Existing users with a saved location go directly to their Dashboard.
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (context) => hasSavedLocation
              ? _buildRoleDashboard(isResident)
              : _buildFirstTimeMapScreen(isResident),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst("Exception: ", ""))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,

      appBar: AppBar(
        backgroundColor: const Color(0xFF2196F3),
        foregroundColor: Colors.white,
        centerTitle: true,
        title: const Text(
          "Login",
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 24),
        ),
      ),

      body: SingleChildScrollView(
        padding: const EdgeInsets.all(26),
        child: Column(
          children: [
            const SizedBox(height: 60),

            // Login Icon
            Container(
              height: 100,
              width: 100,
              decoration: const BoxDecoration(
                color: Color(0xFF2196F3),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.login, color: Colors.white, size: 55),
            ),

            const SizedBox(height: 25),

            // Welcome Text
            const Text(
              "Welcome Back",
              style: TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),

            const SizedBox(height: 8),

            const Text(
              "Login to your Daily Visitor account",
              style: TextStyle(fontSize: 20, color: Colors.grey),
            ),

            const SizedBox(height: 45),

            // Email
            TextField(
              controller: emailController,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(
                prefixIcon: const Icon(
                  Icons.email_outlined,
                  color: Color(0xFF2196F3),
                ),
                hintText: "Email",
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 25),

            // Password
            TextField(
              controller: passwordController,
              obscureText: !showPassword,
              decoration: InputDecoration(
                prefixIcon: const Icon(
                  Icons.lock_outline,
                  color: Color(0xFF2196F3),
                ),
                hintText: "Password",

                suffixIcon: IconButton(
                  icon: Icon(
                    showPassword ? Icons.visibility : Icons.visibility_off,
                  ),
                  onPressed: () {
                    setState(() {
                      showPassword = !showPassword;
                    });
                  },
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 30),

            // Login Button
            SizedBox(
              width: double.infinity,
              height: 68,
              child: ElevatedButton(
                onPressed: loginUser,
                // () {
                //   // Backend will be connected later.
                //   // For now this button is only UI.

                //   // print("Email: ${emailController.text}");
                //   // print("Password: ${passwordController.text}");
                // },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2196F3),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15),
                  ),
                ),

                child: const Text(
                  "Login",
                  style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold),
                ),
              ),
            ),

            const SizedBox(height: 30),

            // Signup
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text(
                  "Don't have an account? ",
                  style: TextStyle(fontSize: 18, color: Colors.grey),
                ),

                TextButton(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => const SignupScreen(),
                      ),
                    );
                  },
                  child: const Text(
                    "Sign Up",
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),

            if (isAdsFeatureEnabled) ...[
              const SizedBox(height: 24),

              // Admin Demo Login (FYP Demo Only)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F7FB),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.blueGrey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.admin_panel_settings_outlined,
                          color: Color(0xFF1565C0),
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            "Admin Demo Login",
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF1565C0),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            emailController.text = kFypDemoAdminEmail;
                            passwordController.text = kFypDemoAdminPassword;
                          },
                          child: const Text("Fill"),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      "Email: $kFypDemoAdminEmail",
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    SelectableText(
                      "Password: $kFypDemoAdminPassword",
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      "FYP demo only — offline local Admin account.",
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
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
