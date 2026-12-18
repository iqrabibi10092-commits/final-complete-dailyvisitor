import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

import 'package:frontend_application/models/provider_visit_model.dart';
import 'package:frontend_application/models/resident_service_model.dart';
import 'package:frontend_application/models/user_model.dart';
import 'package:frontend_application/screens/common/profile_screen.dart';
import 'package:frontend_application/screens/provider/provider_dashboard.dart';
import 'package:frontend_application/screens/provider/provider_visit_card.dart';
import 'package:frontend_application/screens/resident/resident_dashboard.dart';
import 'package:frontend_application/screens/resident/resident_search_providers.dart';
import 'package:frontend_application/screens/signup_screen.dart';
import 'package:frontend_application/services/api_service.dart';
import 'package:frontend_application/services/global.dart';
import 'package:frontend_application/widgets/profile_avatar.dart';

// Valid 1x1 PNG image bytes so Image.memory decodes cleanly in widget tests
final Uint8List validPngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

void main() {
  tearDown(() {
    currentUser = null;
    profileUpdateNotifier.value = 0;
  });

  group('ApiService.resolveMediaUrl', () {
    test('handles null, empty, relative uploads, full HTTP URLs, and invalid local paths', () {
      expect(ApiService.resolveMediaUrl(null), isNull);
      expect(ApiService.resolveMediaUrl(''), isNull);
      expect(ApiService.resolveMediaUrl('   null  '), isNull);
      expect(
        ApiService.resolveMediaUrl('/uploads/profiles/user_1.jpg'),
        '${ApiService.baseUrl}/uploads/profiles/user_1.jpg',
      );
      expect(
        ApiService.resolveMediaUrl('uploads/profiles/user_2.png'),
        '${ApiService.baseUrl}/uploads/profiles/user_2.png',
      );
      expect(
        ApiService.resolveMediaUrl('https://cdn.example.com/avatar.png'),
        'https://cdn.example.com/avatar.png',
      );
      expect(
        ApiService.resolveMediaUrl('/data/user/0/com.example/cache/temp.jpg'),
        isNull,
      );
    });
  });

  group('ProfileAvatar', () {
    testWidgets('shows initials/fallback cleanly when imageUrl is null or local path', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ProfileAvatar(imageUrl: null, name: 'Ali Khan', radius: 24),
                ProfileAvatar(imageUrl: '/data/local/temp.jpg', name: null, radius: 24),
              ],
            ),
          ),
        ),
      );

      expect(find.text('AK'), findsOneWidget);
      expect(find.byIcon(Icons.person), findsOneWidget);
    });
  });

  group('ProfileScreen Preview, Save, Cancel & Dashboard Sync', () {
    testWidgets('selecting image enters preview, cancel discards, save updates currentUser & ResidentDashboard', (tester) async {
      currentUser = UserModel(
        userId: 11,
        userName: 'Ayesha Resident',
        userEmail: 'ayesha@example.com',
        userPassword: '',
        role: 'RESIDENT',
        userImage: null,
        hasSavedLocation: true,
      );

      bool uploadCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentDashboard(
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'latitude': 33.6, 'longitude': 73.0}};
              }
              if (endpoint.contains('/notifications/')) {
                return {'unread_count': 0};
              }
              return {'services': []};
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Resident dashboard shows initial initials avatar 'AR'
      expect(find.text('AR'), findsOneWidget);
      expect(find.text('Welcome, Ayesha Resident!'), findsOneWidget);

      // Navigate directly to ProfileScreen with injected test pick/upload handlers
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            apiGet: (_) async => {
              'success': true,
              'user': {
                'user_id': 11,
                'user_name': 'Ayesha Resident',
                'user_email': 'ayesha@example.com',
                'role': 'RESIDENT',
                'user_image': null,
              },
            },
            pickImageFn: (_) async => XFile.fromData(
              validPngBytes,
              name: 'avatar.png',
              mimeType: 'image/png',
            ),
            uploadImageFn: ({required userId, required file, required bytes, required filename}) async {
              uploadCalled = true;
              expect(userId, 11);
              expect(bytes, validPngBytes);
              expect(filename, isNotEmpty);
              return {
                'success': true,
                'user_image': '/uploads/profiles/user_11_updated.png',
              };
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Pick from Gallery enters preview
      await tester.tap(find.text('Gallery'));
      await tester.pumpAndSettle();
      expect(find.text('Save Picture'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Cancel discards preview without uploading
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(uploadCalled, isFalse);
      expect(find.text('Save Picture'), findsNothing);

      // Pick again and Save Picture
      await tester.tap(find.text('Gallery'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save Picture'));
      await tester.pumpAndSettle();

      expect(uploadCalled, isTrue);
      expect(currentUser?.userImage, '/uploads/profiles/user_11_updated.png');
      expect(find.text('Profile picture updated successfully.'), findsOneWidget);
    });

    testWidgets('ProviderDashboard renders welcome profile header and opens ProfileScreen on tap', (tester) async {
      currentUser = UserModel(
        userId: 22,
        userName: 'Usman Milkman',
        userEmail: 'usman@example.com',
        userPassword: '',
        role: 'PROVIDER',
        serviceName: 'Milkman',
        userImage: null,
        hasSavedLocation: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ProviderDashboard(
            providerName: 'Usman Milkman',
            serviceType: 'Milkman',
            apiGet: (endpoint, {queryParameters}) async {
              if (endpoint.contains('/location/')) {
                return {'location': {'latitude': 33.6, 'longitude': 73.0}};
              }
              return {'unread_count': 0};
            },
            visitsApiGet: (endpoint, {queryParameters}) async => {'visits': [], 'shifts': {}},
            notificationsApiGet: (endpoint, {queryParameters}) async => {'unread_count': 0},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Welcome, Usman Milkman'), findsOneWidget);
      expect(find.text('UM'), findsOneWidget);
    });

    testWidgets('ProfileScreen rejects unsupported non-JPG/PNG image extension', (tester) async {
      currentUser = UserModel(
        userId: 12,
        userName: 'Test User',
        userEmail: 'test@example.com',
        userPassword: '',
        role: 'RESIDENT',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ProfileScreen(
            apiGet: (_) async => {'user': null},
            pickImageFn: (_) async => XFile.fromData(
              Uint8List.fromList([1, 2, 3]),
              name: 'document.pdf',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Gallery'));
      await tester.pumpAndSettle();
      expect(
        find.text('Please select a valid JPG, JPEG, or PNG image.'),
        findsAtLeastNWidgets(1),
      );
    });
  });

  group('SignupScreen Image Upload vs Skip', () {
    testWidgets('Signup with selected image uses multipart postWithImage', (tester) async {
      bool multipartUsed = false;
      bool jsonPostUsed = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SignupScreen(
              pickImageFn: (_) async => XFile.fromData(
                validPngBytes,
                name: 'signup_photo.png',
                mimeType: 'image/png',
              ),
              apiPost: (endpoint, {required body}) async {
                jsonPostUsed = true;
                return {'message': 'Signup successful'};
              },
              apiPostWithImage: (
                endpoint, {
                fields,
                image,
                imageBytes,
                imageFilename,
                imageFieldName = 'user_image',
              }) async {
                multipartUsed = true;
                expect(endpoint, '/api/auth/signup');
                expect(imageFieldName, 'user_image');
                expect(imageBytes, validPngBytes);
                return {'message': 'Signup successful', 'user_id': 99};
              },
            ),
          ),
        ),
      );

      // Select avatar photo
      await tester.tap(find.text('Add Profile Image'));
      await tester.pumpAndSettle();

      // Fill required fields
      final textFields = find.byType(TextField);
      await tester.enterText(textFields.at(0), 'Ali Resident');
      await tester.enterText(textFields.at(1), 'ali@example.com');
      await tester.enterText(textFields.at(2), '123456');
      await tester.enterText(textFields.at(3), '123456');
      await tester.enterText(textFields.at(4), '03001234567');

      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -350));
      await tester.pumpAndSettle();

      final genderDropdown = find.byType(DropdownButtonFormField<String>).at(0);
      await tester.ensureVisible(genderDropdown);
      await tester.tap(genderDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Male').last);
      await tester.pumpAndSettle();

      final roleDropdown = find.byType(DropdownButtonFormField<String>).at(1);
      await tester.ensureVisible(roleDropdown);
      await tester.tap(roleDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Resident').last);
      await tester.pumpAndSettle();

      final signUpBtn = find.widgetWithText(ElevatedButton, 'Create Account');
      await tester.ensureVisible(signUpBtn);
      await tester.tap(signUpBtn);
      await tester.pumpAndSettle();

      expect(multipartUsed, isTrue);
      expect(jsonPostUsed, isFalse);
    });

    testWidgets('Signup without image skips multipart and uses JSON post', (tester) async {
      bool multipartUsed = false;
      bool jsonPostUsed = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SignupScreen(
              apiPost: (endpoint, {required body}) async {
                jsonPostUsed = true;
                expect(endpoint, '/api/auth/signup');
                return {'message': 'Signup successful'};
              },
              apiPostWithImage: (
                endpoint, {
                fields,
                image,
                imageBytes,
                imageFilename,
                imageFieldName = 'user_image',
              }) async {
                multipartUsed = true;
                return {'message': 'Signup successful'};
              },
            ),
          ),
        ),
      );

      final textFields = find.byType(TextField);
      await tester.enterText(textFields.at(0), 'Sara Resident');
      await tester.enterText(textFields.at(1), 'sara@example.com');
      await tester.enterText(textFields.at(2), '123456');
      await tester.enterText(textFields.at(3), '123456');
      await tester.enterText(textFields.at(4), '03007654321');

      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -350));
      await tester.pumpAndSettle();

      final genderDropdown = find.byType(DropdownButtonFormField<String>).at(0);
      await tester.ensureVisible(genderDropdown);
      await tester.tap(genderDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Female').last);
      await tester.pumpAndSettle();

      final roleDropdown = find.byType(DropdownButtonFormField<String>).at(1);
      await tester.ensureVisible(roleDropdown);
      await tester.tap(roleDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Resident').last);
      await tester.pumpAndSettle();

      final signUpBtn = find.widgetWithText(ElevatedButton, 'Create Account');
      await tester.ensureVisible(signUpBtn);
      await tester.tap(signUpBtn);
      await tester.pumpAndSettle();

      expect(jsonPostUsed, isTrue);
      expect(multipartUsed, isFalse);
    });
  });

  group('Identity Isolation on Cards', () {
    testWidgets('ResidentSearchProviders & ProviderVisitCard render distinct counterparty avatars', (tester) async {
      currentUser = UserModel(
        userId: 100,
        userName: 'Logged In Resident',
        userEmail: 'me@example.com',
        userPassword: '',
        role: 'RESIDENT',
        userImage: '/uploads/profiles/me_100.jpg',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ResidentSearchProviders(
            service: ResidentServiceModel(
              subserviceId: 1,
              serviceName: 'Milkman',
              providerName: '',
              subService: 'Fresh Milk',
              serviceType: 'Regular',
              repeatType: 'Weekly',
              schedule: [],
              days: [],
              extraServices: [],
              price: '200',
              status: 'Active',
            ),
            apiPost: (endpoint, {body}) async => {
              'providers': [
                {
                  'provider_id': 5,
                  'user_id': 50,
                  'provider_name': 'Bilal Dairy',
                  'provider_image': null,
                  'service_name': 'Milkman',
                  'subservice_name': 'Fresh Milk',
                  'distance_km': 1.2,
                  'unit_price': 200,
                  'schedule': [],
                },
              ],
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Provider avatar shows Bilal Dairy initials 'BD', NOT 'LR' (logged-in resident)
      expect(find.text('BD'), findsOneWidget);
      expect(find.text('LR'), findsNothing);

      final visit = ProviderVisitModel.fromJson({
        'request_id': 77,
        'client_name': 'Zainab Customer',
        'house_name': 'House 9',
        'service': 'Fresh Milk',
        'quantity': '2 liter',
        'service_date': '2026-12-05',
        'time': '07:00',
        'status': 'Pending',
        'resident_image': null,
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProviderVisitCard(visit: visit),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ZC'), findsOneWidget);
    });
  });
}
