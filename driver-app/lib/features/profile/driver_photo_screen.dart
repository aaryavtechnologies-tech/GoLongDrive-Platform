import '../../core/widgets/camera_access.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import '../../core/data/api_service.dart';
import '../../core/data/auth_service.dart';
import 'driver_photo.dart';

String? profilePath(dynamic driver) {
  if (driver is! Map) throw const FormatException('Missing driver profile');
  final value = driver['profileImage'];
  if (value is! String) return null;
  final path = value.trim();
  if (path.startsWith('uploads/profile/') ||
      path.startsWith('/uploads/profile/') ||
      (path.startsWith('https://') &&
          Uri.tryParse(path)?.hasAuthority == true)) {
    return path;
  }
  return null;
}

class DriverPhotoScreen extends StatefulWidget {
  const DriverPhotoScreen(
      {super.key,
      this.requiredPhoto = false,
      this.registrationToken,
      this.capture = takeDriverPhoto});
  final bool requiredPhoto;
  final String? registrationToken;
  final Future<Uint8List?> Function() capture;
  @override
  State<DriverPhotoScreen> createState() => _DriverPhotoScreenState();
}

class _DriverPhotoScreenState extends State<DriverPhotoScreen> {
  final session = AuthService.session.value;
  Uint8List? photo;
  String? error;
  bool cameraDenied = false;
  bool busy = false;
  bool checked = false;
  bool get current => mounted && session == AuthService.session.value;
  @override
  void initState() {
    super.initState();
    if (widget.requiredPhoto) {
      check();
    } else {
      checked = true;
    }
  }

  void finish(String path) {
    if (!current) return;
    if (widget.requiredPhoto) {
      AuthService.photoReady = true;
      context.go('/tabs');
    } else {
      Navigator.of(context).pop(path);
    }
  }

  Future<void> check() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final res = await ApiService.get('/driver/profile');
      if (!current) return;
      if (res.statusCode != 200) throw const FormatException();
      final path = profilePath(jsonDecode(res.body)['data']['driver']);
      if (path != null) {
        finish(path);
        return;
      }
      checked = true;
    } catch (_) {
      error = 'Could not check your profile. Please try again.';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> capture() async {
    setState(() {
      busy = true;
      error = null;
      cameraDenied = false;
      photo = null;
    });
    try {
      final bytes = await widget.capture();
      if (current) photo = bytes;
    } on FormatException catch (e) {
      error = e.message;
    } on PlatformException catch (e) {
      cameraDenied = cameraPermissionDenied(e);
      error = cameraErrorMessage(e);
    } catch (_) {
      error = 'Could not check the photo. Please take another one.';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> upload() async {
    if (!current || photo == null || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final res = await ApiService.uploadPortrait(photo!,
          registrationToken: widget.registrationToken);
      if (!current) return;
      if (res.statusCode == 401 && widget.registrationToken != null) {
        error = 'Registration expired. Sign in again to continue.';
        return;
      }
      if (res.statusCode != 200) throw const FormatException();
      final path = profilePath(jsonDecode(res.body)['data']['driver']);
      if (path == null) throw const FormatException();
      finish(path);
    } catch (_) {
      error = 'Photo could not be saved. Check your connection and retry.';
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
        canPop: !busy && !widget.requiredPhoto,
        child: Scaffold(
            appBar: AppBar(
                automaticallyImplyLeading: !widget.requiredPhoto,
                title: const Text('Driver photo')),
            body: SafeArea(
                child: Center(
                    child: SingleChildScrollView(
                        padding: const EdgeInsets.all(24),
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 440),
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (checked) ...[
                                    CircleAvatar(
                                        radius: 94,
                                        backgroundColor:
                                            colors.primaryContainer,
                                        child: photo == null
                                            ? Icon(Icons.face_outlined,
                                                size: 104,
                                                color:
                                                    colors.onPrimaryContainer)
                                            : ClipOval(
                                                child: Image.memory(photo!,
                                                    width: 188,
                                                    height: 188,
                                                    fit: BoxFit.cover))),
                                    const SizedBox(height: 24),
                                    Text(
                                        photo == null
                                            ? 'Add your driver photo'
                                            : 'Check your photo',
                                        style: Theme.of(context)
                                            .textTheme
                                            .headlineSmall,
                                        textAlign: TextAlign.center),
                                    const SizedBox(height: 12),
                                    const Text(
                                        'Passengers will see this photo to recognise you at pickup. A clear face photo is required to continue.',
                                        textAlign: TextAlign.center),
                                    const SizedBox(height: 20),
                                    if (photo == null)
                                      const Text(
                                          '• Stand in even light and hold the phone steady.\n• Look straight ahead with both eyes open.\n• Remove sunglasses and masks. Only you should be in the frame.',
                                          style: TextStyle(height: 1.6)),
                                  ] else
                                    Text(busy
                                        ? 'Checking your profile…'
                                        : 'Profile unavailable'),
                                  if (error != null)
                                    Padding(
                                        padding: const EdgeInsets.only(top: 16),
                                        child: Semantics(
                                            liveRegion: true,
                                            child: Text(error!,
                                                style: TextStyle(
                                                    color: colors.error),
                                                textAlign: TextAlign.center))),
                                  if (cameraDenied && !busy)
                                    TextButton(
                                        onPressed: () =>
                                            openCameraSettings(context),
                                        child: const Text('Open settings')),
                                  const SizedBox(height: 24),
                                  if (busy)
                                    const CircularProgressIndicator()
                                  else ...[
                                    SizedBox(
                                        width: double.infinity,
                                        height: 52,
                                        child: FilledButton.icon(
                                            onPressed: !checked
                                                ? check
                                                : photo == null
                                                    ? capture
                                                    : upload,
                                            icon: Icon(!checked
                                                ? Icons.refresh
                                                : photo == null
                                                    ? Icons.camera_alt_outlined
                                                    : Icons
                                                        .cloud_upload_outlined),
                                            label: Text(!checked
                                                ? 'Try again'
                                                : photo == null
                                                    ? 'Take photo'
                                                    : 'Upload photo'))),
                                    if (photo != null)
                                      TextButton(
                                          onPressed: capture,
                                          child: const Text('Retake photo')),
                                    if (widget.requiredPhoto)
                                      const TextButton(
                                          onPressed: AuthService.clearAuth,
                                          child: Text('Sign out')),
                                  ]
                                ])))))));
  }
}
