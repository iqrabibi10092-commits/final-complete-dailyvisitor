import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/admin/admin_dashboard.dart';
import 'package:frontend_application/services/ad_feature_config.dart';
import 'package:frontend_application/services/global.dart';

void main() {
  group('AdminDashboard Dialog Lifecycle', () {
    late UserModel? prevUser;

    setUp(() {
      prevUser = currentUser;
      debugSetAdvertisementFeatureOverride(true);
      currentUser = UserModel(
        userId: 1,
        userName: 'Admin Demo',
        userEmail: kFypDemoAdminEmail,
        userPassword: '',
        gender: 'Other',
        contactNo: '',
        role: 'ADMIN',
      );
    });

    tearDown(() {
      debugSetAdvertisementFeatureOverride(null);
      currentUser = prevUser;
    });

    Future<dynamic> mockGet(
      List<Map<String, dynamic>> requests,
      String endpoint, {
      Map<String, String>? queryParameters,
      Map<String, String>? headers,
    }) async {
      if (endpoint.contains('/api/ads/settings')) {
        return {
          'success': true,
          'settings': {
            'price_per_day': 100,
            'daily_display_limit': 2,
            'pricing_available': true,
          },
        };
      }
      if (endpoint.contains('/api/ads/requests')) {
        return {'success': true, 'requests': requests};
      }
      return {'success': true};
    }

    Map<String, dynamic> pendingRequest() => {
          'ad_request_id': 11,
          'provider_name': 'Ali Provider',
          'subservice_name': 'Fresh Milk',
          'service_name': 'Milkman',
          'duration_days': 7,
          'rate_per_day_snapshot': 100,
          'calculated_amount': 700,
          'final_amount': 700,
          'status': 'Pending Admin Review',
        };

    Map<String, dynamic> paymentSubmittedRequest() => {
          'ad_request_id': 12,
          'provider_name': 'Ali Provider',
          'subservice_name': 'Fresh Milk',
          'service_name': 'Milkman',
          'duration_days': 7,
          'rate_per_day_snapshot': 100,
          'calculated_amount': 700,
          'final_amount': 700,
          'status': 'Payment Submitted — Waiting for Admin Approval',
        };

    testWidgets('Accept & Request Payment dialog submits and closes cleanly',
        (tester) async {
      int postCalls = 0;
      Map<String, dynamic>? sentBody;
      await tester.pumpWidget(
        MaterialApp(
          home: AdminDashboard(
            apiGet: (e, {queryParameters, headers}) => mockGet(
              [pendingRequest()],
              e,
              queryParameters: queryParameters,
              headers: headers,
            ),
            apiPost: (e, {body, headers}) async {
              postCalls++;
              sentBody = body;
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request Payment'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Optional message to Provider'),
        'Please pay demo amount',
      );
      await tester.tap(find.text('Send Payment Request'));
      await tester.pumpAndSettle();

      expect(postCalls, 1);
      expect(sentBody?['action'], 'accept');
      expect(sentBody?['message'], 'Please pay demo amount');
      expect(find.text('Send Payment Request'), findsNothing);
    });

    testWidgets('Approve & Activate payment dialog submits and closes cleanly',
        (tester) async {
      int postCalls = 0;
      Map<String, dynamic>? sentBody;
      await tester.pumpWidget(
        MaterialApp(
          home: AdminDashboard(
            apiGet: (e, {queryParameters, headers}) => mockGet(
              [paymentSubmittedRequest()],
              e,
              queryParameters: queryParameters,
              headers: headers,
            ),
            apiPost: (e, {body, headers}) async {
              postCalls++;
              sentBody = body;
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Approve & Activate'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Approval note (optional)'),
        'Looks good',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Approve & Activate').last);
      await tester.pumpAndSettle();

      expect(postCalls, 1);
      expect(sentBody?['action'], 'approve');
      expect(sentBody?['reason'], 'Looks good');
      expect(find.text('Approve Payment & Activate Ad'), findsNothing);
    });

    testWidgets('Cancel dialog closes cleanly without calling API',
        (tester) async {
      int postCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AdminDashboard(
            apiGet: (e, {queryParameters, headers}) => mockGet(
              [pendingRequest()],
              e,
              queryParameters: queryParameters,
              headers: headers,
            ),
            apiPost: (e, {body, headers}) async {
              postCalls++;
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request Payment'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(postCalls, 0);
      expect(find.text('Send Payment Request'), findsNothing);
    });

    testWidgets('Submission failure shows inline error and allows retry without crash',
        (tester) async {
      int attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AdminDashboard(
            apiGet: (e, {queryParameters, headers}) => mockGet(
              [pendingRequest()],
              e,
              queryParameters: queryParameters,
              headers: headers,
            ),
            apiPost: (e, {body, headers}) async {
              attempts++;
              if (attempts == 1) throw Exception('Server temporarily busy');
              return {'success': true};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request Payment'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send Payment Request'));
      await tester.pumpAndSettle();

      expect(attempts, 1);
      expect(find.text('Server temporarily busy'), findsOneWidget);
      expect(find.text('Send Payment Request'), findsOneWidget);

      await tester.tap(find.text('Send Payment Request'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text('Send Payment Request'), findsNothing);
    });

    testWidgets('Repeated taps while submitting do not send duplicates',
        (tester) async {
      final completer = Completer<Map<String, dynamic>>();
      int postCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: AdminDashboard(
            apiGet: (e, {queryParameters, headers}) => mockGet(
              [pendingRequest()],
              e,
              queryParameters: queryParameters,
              headers: headers,
            ),
            apiPost: (e, {body, headers}) {
              postCalls++;
              return completer.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request Payment'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send Payment Request'));
      await tester.pump();
      expect(find.text('Sending...'), findsOneWidget);
      await tester.tap(find.text('Sending...'), warnIfMissed: false);
      await tester.pump();

      completer.complete({'success': true});
      await tester.pumpAndSettle();
      expect(postCalls, 1);
    });

    testWidgets('Leaving screen during async submit causes no crash',
        (tester) async {
      final completer = Completer<Map<String, dynamic>>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.push(
                  ctx,
                  MaterialPageRoute(
                    builder: (_) => AdminDashboard(
                      apiGet: (e, {queryParameters, headers}) => mockGet(
                        [pendingRequest()],
                        e,
                        queryParameters: queryParameters,
                        headers: headers,
                      ),
                      apiPost: (e, {body, headers}) => completer.future,
                    ),
                  ),
                ),
                child: const Text('Open Admin'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Admin'));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request Payment'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Send Payment Request'));
      await tester.pump();

      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      nav.pop(); // dialog
      nav.pop(); // AdminDashboard
      await tester.pumpAndSettle();

      completer.complete({'success': true});
      await tester.pumpAndSettle();
      expect(find.text('Open Admin'), findsOneWidget);
    });
  });
}
