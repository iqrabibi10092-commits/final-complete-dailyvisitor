import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/user_model.dart';
import '../services/api_service.dart';
import 'common/profile_screen.dart';

typedef SignupPostFn = Future<dynamic> Function(
  String endpoint, {
  required Map<String, dynamic> body,
});

typedef SignupPostWithImageFn = Future<dynamic> Function(
  String endpoint, {
  Map<String, String>? fields,
  File? image,
  Uint8List? imageBytes,
  String? imageFilename,
  String imageFieldName,
});

class SignupScreen extends StatefulWidget {
  final SignupPostFn? apiPost;
  final SignupPostWithImageFn? apiPostWithImage;
  final ProfilePickImageFn? pickImageFn;

  const SignupScreen({
    super.key,
    this.apiPost,
    this.apiPostWithImage,
    this.pickImageFn,
  });

  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen> {
  // ========================================
  // CONTROLLERS
  // ========================================

  final TextEditingController nameController = TextEditingController();

  final TextEditingController emailController = TextEditingController();

  final TextEditingController passwordController = TextEditingController();

  final TextEditingController confirmPasswordController =
      TextEditingController();

  final TextEditingController contactController = TextEditingController();

  // ========================================
  // VARIABLES
  // ========================================

  String? selectedGender;

  String? selectedRole;

  String? selectedService;

  final List<String> services = ["Milkman", "Garbage Collector", "Newspaper"];

  bool showPassword = false;

  bool showConfirmPassword = false;

  XFile? selectedImage;
  PickedProfileImageData? _selectedImageData;
  bool _isSubmitting = false;

  // ========================================
  // IMAGE PICKER
  // ========================================

  Future<void> _pickImageFromSource(ImageSource source) async {
    try {
      final XFile? image = widget.pickImageFn != null
          ? await widget.pickImageFn!(source)
          : await pickCompressedProfileImage(source);

      if (image == null) return;

      final validated = await readAndValidateProfileImage(image);
      if (!mounted) return;
      setState(() {
        selectedImage = image;
        _selectedImageData = validated;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  Future<void> pickImage() async {
    if (widget.pickImageFn != null) {
      await _pickImageFromSource(ImageSource.gallery);
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: Colors.blue),
              title: const Text('Choose from Gallery'),
              onTap: () {
                Navigator.pop(ctx);
                _pickImageFromSource(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined, color: Colors.blue),
              title: const Text('Take a Photo'),
              onTap: () {
                Navigator.pop(ctx);
                _pickImageFromSource(ImageSource.camera);
              },
            ),
            if (_selectedImageData != null)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.red),
                title: const Text('Remove Photo'),
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() {
                    selectedImage = null;
                    _selectedImageData = null;
                  });
                },
              ),
          ],
        ),
      ),
    );
  }

  // ========================================
  // SIGNUP
  // ========================================

  Future<void> signup() async {
    // ========================================
    // VALIDATION
    // ========================================
    if (nameController.text.isEmpty ||
        emailController.text.isEmpty ||
        passwordController.text.isEmpty ||
        confirmPasswordController.text.isEmpty ||
        contactController.text.isEmpty ||
        selectedGender == null ||
        selectedRole == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text("Please fill all fields")));

      return;
    }

    // Providers must select a service; residents do not have a service type.
    if (selectedRole == "PROVIDER" && selectedService == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please select your service")),
      );

      return;
    }

    // ========================================
    // PASSWORD CHECK
    // ========================================

    if (passwordController.text != confirmPasswordController.text) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text("Passwords do not match")));

      return;
    }

    // ========================================
    // CREATE USER MODEL
    // ========================================

    UserModel user = UserModel(
      userName: nameController.text.trim(),

      userEmail: emailController.text.trim(),

      userPassword: passwordController.text,

      gender: selectedGender!,

      contactNo: contactController.text.trim(),

      role: selectedRole!,
      serviceName: selectedRole == "PROVIDER" ? selectedService : null,

      userImage: selectedImage?.path,
    );

    // ========================================
    // SEND TO SERVER
    // ========================================

    if (_isSubmitting) return;
    setState(() {
      _isSubmitting = true;
    });

    try {
      final dynamic result;
      if (_selectedImageData != null) {
        final multipartPoster = widget.apiPostWithImage ??
            (
              String endpoint, {
              Map<String, String>? fields,
              File? image,
              Uint8List? imageBytes,
              String? imageFilename,
              String imageFieldName = "user_image",
            }) =>
                ApiService.postWithImage(
                  endpoint,
                  fields: fields,
                  image: image,
                  imageBytes: imageBytes,
                  imageFilename: imageFilename,
                  imageFieldName: imageFieldName,
                );

        result = await multipartPoster(
          "/api/auth/signup",
          fields: {
            "user_name": user.userName,
            "user_email": user.userEmail,
            "user_password": user.userPassword,
            "confirm_password": confirmPasswordController.text,
            "gender": user.gender ?? "",
            "contact_no": user.contactNo ?? "",
            "role": user.role,
            "service_name": user.serviceName ?? "",
            if (selectedRole == "PROVIDER" && selectedService != null)
              "service_type": selectedService!,
          },
          image: kIsWeb ? null : File(_selectedImageData!.file.path),
          imageBytes: _selectedImageData!.bytes,
          imageFilename: _selectedImageData!.filename,
          imageFieldName: "user_image",
        );
      } else {
        final jsonPoster = widget.apiPost ?? ApiService.post;
        result = await jsonPoster(
          "/api/auth/signup",
          body: {
            "user_name": user.userName,
            "user_email": user.userEmail,
            "user_password": user.userPassword,
            "confirm_password": confirmPasswordController.text,
            "gender": user.gender ?? "",
            "contact_no": user.contactNo ?? "",
            "role": user.role,
            "service_name": user.serviceName ?? "",
            "service_type": selectedRole == "PROVIDER" ? selectedService : null,
          },
        );
      }

      if (!mounted) return;

      if (result["message"] != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(result["message"])));

        // Go back to Login screen
        Navigator.pop(context);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst("Exception: ", ""))),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  @override
  void dispose() {
    nameController.dispose();
    emailController.dispose();
    passwordController.dispose();
    confirmPasswordController.dispose();
    contactController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,

      // ========================================
      // APP BAR
      // ========================================
      appBar: AppBar(
        backgroundColor: const Color(0xFF2196F3),

        foregroundColor: Colors.white,

        centerTitle: true,

        title: const Text(
          "Sign Up",
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
        ),
      ),

      // ========================================
      // BODY
      // ========================================
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 30),

        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,

          children: [
            // ========================================
            // PROFILE IMAGE
            // ========================================

            Center(
              child: GestureDetector(
                onTap: pickImage,

                child: Stack(
                  children: [
                    // Profile image circle

                    Container(
                      width: 110,
                      height: 110,

                      decoration: BoxDecoration(
                        shape: BoxShape.circle,

                        color: const Color(0xFFE3F2FD),

                        border: Border.all(
                          color: const Color(0xFF2196F3),
                          width: 2,
                        ),
                      ),

                      child: _selectedImageData == null
                          ? const Icon(
                              Icons.person,
                              size: 60,
                              color: Color(0xFF2196F3),
                            )
                          : ClipOval(
                              child: Image.memory(
                                _selectedImageData!.bytes,
                                fit: BoxFit.cover,
                                width: 110,
                                height: 110,
                              ),
                            ),
                    ),

                    // Add image button
                    Positioned(
                      bottom: 0,
                      right: 0,

                      child: Container(
                        width: 38,
                        height: 38,

                        decoration: const BoxDecoration(
                          color: Color(0xFF2196F3),

                          shape: BoxShape.circle,
                        ),

                        child: const Icon(
                          Icons.camera_alt,
                          color: Colors.white,
                          size: 21,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 8),

            // Image text
            Center(
              child: GestureDetector(
                onTap: pickImage,
                child: Text(
                  _selectedImageData == null
                      ? "Add Profile Image"
                      : "Change Profile Image",
                  style: const TextStyle(
                    color: Color(0xFF2196F3),
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),

            const SizedBox(height: 25),

            // ========================================
            // TITLE
            // ========================================
            const Center(
              child: Text(
                "Create Account",
                style: TextStyle(
                  fontSize: 32,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
              ),
            ),

            const SizedBox(height: 8),

            const Center(
              child: Text(
                "Create your Daily Visitor account",
                style: TextStyle(fontSize: 17, color: Colors.grey),
              ),
            ),

            const SizedBox(height: 35),

            // ========================================
            // NAME
            // ========================================
            const Text(
              "Full Name",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: nameController,

              decoration: InputDecoration(
                hintText: "Enter your name",

                prefixIcon: const Icon(
                  Icons.person_outline,
                  color: Color(0xFF2196F3),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ========================================
            // EMAIL
            // ========================================
            const Text(
              "Email",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: emailController,

              keyboardType: TextInputType.emailAddress,

              decoration: InputDecoration(
                hintText: "Enter your email",

                prefixIcon: const Icon(
                  Icons.email_outlined,
                  color: Color(0xFF2196F3),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ========================================
            // PASSWORD
            // ========================================
            const Text(
              "Password",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: passwordController,

              obscureText: !showPassword,

              decoration: InputDecoration(
                hintText: "Enter your password",

                prefixIcon: const Icon(
                  Icons.lock_outline,
                  color: Color(0xFF2196F3),
                ),

                suffixIcon: IconButton(
                  onPressed: () {
                    setState(() {
                      showPassword = !showPassword;
                    });
                  },

                  icon: Icon(
                    showPassword ? Icons.visibility : Icons.visibility_off,
                  ),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ========================================
            // CONFIRM PASSWORD
            // ========================================
            const Text(
              "Confirm Password",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: confirmPasswordController,

              obscureText: !showConfirmPassword,

              decoration: InputDecoration(
                hintText: "Confirm your password",

                prefixIcon: const Icon(
                  Icons.lock_outline,
                  color: Color(0xFF2196F3),
                ),

                suffixIcon: IconButton(
                  onPressed: () {
                    setState(() {
                      showConfirmPassword = !showConfirmPassword;
                    });
                  },

                  icon: Icon(
                    showConfirmPassword
                        ? Icons.visibility
                        : Icons.visibility_off,
                  ),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ========================================
            // GENDER DROPDOWN
            // ========================================
            const Text(
              "Gender",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            DropdownButtonFormField<String>(
              value: selectedGender,

              decoration: InputDecoration(
                hintText: "Select gender",

                prefixIcon: const Icon(
                  Icons.person_outline,
                  color: Color(0xFF2196F3),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),

              items: const [
                DropdownMenuItem(value: "Male", child: Text("Male")),

                DropdownMenuItem(value: "Female", child: Text("Female")),
              ],

              onChanged: (value) {
                setState(() {
                  selectedGender = value;
                });
              },
            ),

            const SizedBox(height: 20),

            // ========================================
            // CONTACT NUMBER
            // ========================================
            const Text(
              "Contact Number",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: contactController,

              keyboardType: TextInputType.phone,

              decoration: InputDecoration(
                hintText: "Enter your contact number",

                prefixIcon: const Icon(
                  Icons.phone_outlined,
                  color: Color(0xFF2196F3),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ========================================
            // ROLE DROPDOWN
            // ========================================
            const Text(
              "Role",
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),

            const SizedBox(height: 8),

            DropdownButtonFormField<String>(
              value: selectedRole,

              decoration: InputDecoration(
                hintText: "Select role",

                prefixIcon: const Icon(
                  Icons.manage_accounts_outlined,
                  color: Color(0xFF2196F3),
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(15),
                ),
              ),

              items: const [
                DropdownMenuItem(value: "RESIDENT", child: Text("Resident")),

                DropdownMenuItem(value: "PROVIDER", child: Text("Provider")),
              ],

              onChanged: (value) {
                setState(() {
                  selectedRole = value;
                  if (value != "PROVIDER") {
                    selectedService = null;
                  }
                });
              },
            ),

            const SizedBox(height: 20),

            if (selectedRole == "PROVIDER") ...[
              const SizedBox(height: 20),

              const Text(
                "Service",
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              //Add Service dropdown after Role
              const SizedBox(height: 8),

              DropdownButtonFormField<String>(
                value: selectedService,

                decoration: InputDecoration(
                  hintText: "Select your service",

                  prefixIcon: const Icon(
                    Icons.home_repair_service,
                    color: Color(0xFF2196F3),
                  ),

                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(15),
                  ),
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
            ],
            const SizedBox(height: 8),

            // ========================================
            // CREATE ACCOUNT BUTTON
            // ========================================
            SizedBox(
              width: double.infinity,
              height: 65,

              child: ElevatedButton(
                onPressed: _isSubmitting ? null : signup,

                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2196F3),

                  foregroundColor: Colors.white,

                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15),
                  ),
                ),

                child: _isSubmitting
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2.5,
                        ),
                      )
                    : const Text(
                        "Create Account",
                        style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold),
                      ),
              ),
            ),

            const SizedBox(height: 20),

            // ========================================
            // LOGIN
            // ========================================
            Center(
              child: TextButton(
                onPressed: () {
                  Navigator.pop(context);
                },

                child: const Text(
                  "Already have an account? Login",
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ),

            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}
