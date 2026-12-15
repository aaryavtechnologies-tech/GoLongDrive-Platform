import '../../profile/driver_photo_screen.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import '../../../app/theme.dart';
import '../../../core/widgets/document_upload_card.dart';
import '../registration_provider.dart';
import '../registration_step_scaffold.dart';

class PhotoStep extends StatefulWidget {
  final RegistrationData registration;
  const PhotoStep({super.key, required this.registration});

  @override
  State<PhotoStep> createState() => _PhotoStepState();
}

class _PhotoStepState extends State<PhotoStep> {
  late String? _profilePhoto = widget.registration.profilePhoto;
  late String? _selfiePhoto = widget.registration.selfiePhoto;
  late String? _vehicleFrontPhoto = widget.registration.vehicleFrontPhoto;

  String? _error;

  bool _validate() {
    final allUploaded =
        [_profilePhoto, _selfiePhoto, _vehicleFrontPhoto].every((p) => p != null && p.isNotEmpty);
    setState(() => _error = allUploaded ? null : 'Please add all 3 photos to continue');
    return allUploaded;
  }

  void _handleNext() {
    if (!_validate()) return;
    widget.registration.update(() {
      widget.registration.profilePhoto = _profilePhoto;
      widget.registration.selfiePhoto = _selfiePhoto;
      widget.registration.vehicleFrontPhoto = _vehicleFrontPhoto;
    });
    widget.registration.nextStep();
    context.pushReplacement('/auth/register/review', extra: widget.registration);
  }

  void _handleBack() {
    widget.registration.previousStep();
    context.pushReplacement('/auth/register/docs-vehicle', extra: widget.registration);
  }

  @override
  Widget build(BuildContext context) {
    return RegistrationStepScaffold(
      registration: widget.registration,
      onNext: _handleNext,
      onBack: _handleBack,
      nextLabel: 'Review Application',
      headerIcon: Icons.camera_alt_outlined,
      headerTitle: 'Verification Photos',
      headerSubtitle: 'A profile photo, a live selfie, and a front shot of your vehicle',
      children: [
        OutlinedButton.icon(
          icon: Icon(_profilePhoto == null ? Icons.camera_alt_outlined : Icons.check_circle),
          label: Text(_profilePhoto == null ? 'Take passenger-facing profile photo' : 'Profile photo uploaded • Retake'),
          onPressed: () async {
            final token = widget.registration.jwtToken;
            if (token == null || token.isEmpty) {
              setState(() => _error = 'Please sign in again to upload your photo.');
              return;
            }
            final path = await Navigator.of(context).push<String>(MaterialPageRoute(
              builder: (_) => DriverPhotoScreen(registrationToken: token),
            ));
            if (mounted && path != null) setState(() => _profilePhoto = path);
          },
        ),
        const SizedBox(height: 14),
        DocumentUploadCard(
          title: 'Live Selfie',
          subtitle: 'Tap to take a selfie',
          imagePath: _selfiePhoto,
          icon: Icons.face_outlined,
          source: ImageSource.camera,
          jwtToken: widget.registration.jwtToken,
          onChanged: (p) => setState(() => _selfiePhoto = p),
        ),
        const SizedBox(height: 14),
        DocumentUploadCard(
          title: 'Vehicle — Front View',
          subtitle: 'Tap to take a photo',
          imagePath: _vehicleFrontPhoto,
          icon: Icons.directions_car_outlined,
          source: ImageSource.camera,
          jwtToken: widget.registration.jwtToken,
          onChanged: (p) => setState(() => _vehicleFrontPhoto = p),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          Text(_error!, style: const TextStyle(color: AppColors.error, fontSize: 12)),
        ],
      ],
    );
  }
}
