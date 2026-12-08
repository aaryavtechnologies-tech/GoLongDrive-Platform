import 'package:flutter/material.dart';
import 'auth_service.dart';

class UserController extends ChangeNotifier {
  Map<String, dynamic>? _userProfile;
  bool _isLoading = false;
  String? _error;
  int? _lastErrorStatusCode;

  Map<String, dynamic>? get userProfile => _userProfile;
  bool get isLoading => _isLoading;
  String? get error => _error;
  int? get lastErrorStatusCode => _lastErrorStatusCode;

  bool get isLoggedIn => _userProfile != null;

  Future<void> fetchProfile() async {
    _isLoading = true;
    _error = null;
    _lastErrorStatusCode = null;
    notifyListeners();

    try {
      final profile = await AuthService.getUserProfile();
      _userProfile = profile;
      _lastErrorStatusCode = null;
    } catch (e) {
      _error = e.toString();
      if (e is AuthServiceException) {
        _lastErrorStatusCode = e.statusCode;
        if (e.statusCode == 401 || e.statusCode == 403) {
          _userProfile = null;
        }
      }
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    await AuthService.logout();
    _userProfile = null;
    _error = null;
    _lastErrorStatusCode = null;
    notifyListeners();
  }

  void setProfile(Map<String, dynamic> profile) {
    _userProfile = profile;
    _error = null;
    _lastErrorStatusCode = null;
    notifyListeners();
  }

  void clearProfile() {
    _userProfile = null;
    _error = null;
    _lastErrorStatusCode = null;
    notifyListeners();
  }
}
