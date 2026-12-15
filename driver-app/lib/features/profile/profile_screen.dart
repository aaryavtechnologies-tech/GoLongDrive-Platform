import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../app/theme.dart';
import '../../core/config/env_config.dart';
import '../../core/constants/app_legal_info.dart';
import '../../core/data/api_service.dart';
import '../../core/data/auth_service.dart';
import '../../core/widgets/card_decoration.dart';
import '../../core/widgets/error_state.dart';

/// Matches app/(tabs)/profile.tsx (§5.11) — Profile tab.
/// Avatar + name/rating header, stat row, and a settings-style menu list.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _loading = true;
  bool _refreshing = false;
  String _errorMsg = '';
  
  Map<String, dynamic>? _profileData;

  @override
  void initState() {
    super.initState();
    ThemeService.instance.themeMode.addListener(_onThemeUpdated);
    _fetchData();
  }

  void _onThemeUpdated() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ThemeService.instance.themeMode.removeListener(_onThemeUpdated);
    super.dispose();
  }

  Future<void> _fetchData() async {
    if (!mounted) return;
    setState(() {
      if (!_refreshing) _loading = true;
      _errorMsg = '';
    });

    try {
      final res = await ApiService.get('/driver/profile');
      if (res.statusCode == 200) {
        final bodyData = jsonDecode(res.body);
        final decoded = bodyData['data'] ?? {};
        _profileData = decoded['driver'] ?? decoded;
      } else if (res.statusCode == 401) {
        if (mounted) setState(() => _errorMsg = '401');
        return;
      } else {
        throw Exception('Failed to load profile (Status: ${res.statusCode})');
      }
    } catch (e) {
      debugPrint('Profile fetch error: $e');
      if (mounted) setState(() => _errorMsg = 'Failed to load profile: $e');
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _onRefresh() async {
    _refreshing = true;
    await _fetchData();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && !_refreshing) {
      return const SafeArea(
        child: Center(child: CircularProgressIndicator(color: AppColors.gold)),
      );
    }

    if (_errorMsg.isNotEmpty && !_refreshing) {
      final isAuthError = _errorMsg.contains('401') || _errorMsg.toLowerCase().contains('unauthorized');
      if (isAuthError) {
        return Scaffold(
          backgroundColor: AppColors.background,
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: AppColors.gold.withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: AppColors.gold.withValues(alpha: 0.3),
                        width: 1,
                      ),
                    ),
                    child: const Icon(
                      Icons.lock_outline_rounded,
                      size: 48,
                      color: AppColors.gold,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Session Expired',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'You have been logged out. Please log in again.',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 14,
                      height: 1.5,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 32),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: () async {
                        await AuthService.clearAuth();
                        if (context.mounted) context.go('/login');
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.gold,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 2,
                      ),
                      child: const Text(
                        'Log In Again',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      return Scaffold(
        body: Column(
          children: [
            Expanded(
              child: ErrorStateWidget(
                title: 'Oops!',
                message: _errorMsg,
                onRetry: _onRefresh,
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(24.0),
              child: SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.error.withValues(alpha: 0.1),
                    foregroundColor: AppColors.error,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                  onPressed: () async {
                    await AuthService.clearAuth();
                    if (context.mounted) context.go('/login');
                  },
                  child: const Text('Force Log Out', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.error)),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final p = _profileData ?? {};
    final name = p['fullName'] ?? 'Driver';
    final rating = p['rating'] ?? 5.0;
    final totalTrips = p['totalTrips'] ?? 0;
    final phone = p['phoneNumber'] ?? 'N/A';
    final email = p['email'] ?? 'N/A';
    
    // Safely extract vehicle data
    final vehicle = p['vehicle'] as Map<String, dynamic>? ?? {};
    final vehicleModel = vehicle['model'] ?? vehicle['type'] ?? 'N/A';
    final vehicleNumber = vehicle['registrationNumber'] ?? vehicle['rcNumber'] ?? 'N/A';
    final vehicleBrand = vehicle['brand'] ?? 'N/A';
    final vehicleType = vehicle['type'] ?? 'Sedan';
    final fuelType = vehicle['fuelType'] ?? 'N/A';
    final year = vehicle['manufacturingYear'] ?? 'N/A';
    final seats = vehicle['seatingCapacity'] ?? 'N/A';
    final acAvailable = vehicle['acAvailable'] ?? 'N/A';
    
    // Safely extract documents data
    final docs = p['documents'] as Map<String, dynamic>? ?? {};
    String? rawProfileImg = p['profileImage'] ?? docs['selfiePhoto'];
    final profileImg = (rawProfileImg != null && rawProfileImg.isNotEmpty) 
        ? (rawProfileImg.startsWith('http') ? rawProfileImg : '${EnvConfig.socketUrl}/$rawProfileImg') 
        : null;

    return SafeArea(
      child: RefreshIndicator(
        color: AppColors.gold,
        backgroundColor: AppColors.surface,
        onRefresh: _onRefresh,
        child: ListView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 100),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Profile', style: AppText.cardHeadline),
              IconButton(
                icon: Icon(Icons.refresh, color: AppColors.textSecondary),
                onPressed: _onRefresh,
              )
            ],
          ),
          const SizedBox(height: 10),

          // --- Header card ---
          Container(
            padding: const EdgeInsets.all(20),
            decoration: cardDecoration(radius: 24),
            child: Row(
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.gold, width: 2),
                    image: profileImg != null
                        ? DecorationImage(image: NetworkImage(profileImg), fit: BoxFit.cover)
                        : null,
                  ),
                  child: profileImg == null ? const Icon(Icons.person, color: AppColors.gold, size: 30) : null,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: TextStyle(color: AppColors.textPrimary, fontSize: 18, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(Icons.star, color: AppColors.gold, size: 16),
                          const SizedBox(width: 4),
                          Text('${rating is num ? rating.toStringAsFixed(1) : rating}',
                              style: TextStyle(color: AppColors.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                          const SizedBox(width: 8),
                          Text('· $totalTrips trips',
                              style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // --- Contact + vehicle info card ---
          Container(
            padding: const EdgeInsets.all(20),
            decoration: cardDecoration(radius: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Contact Info', style: AppText.sectionTitle),
                const SizedBox(height: 16),
                _infoRow(Icons.phone_outlined, 'Phone', phone),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.mail_outline, 'Email', email),
                const SizedBox(height: 24),
                
                Text('Vehicle Info', style: AppText.sectionTitle),
                const SizedBox(height: 16),
                _infoRow(Icons.directions_car_outlined, 'Brand & Model', '$vehicleBrand $vehicleModel'),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.confirmation_number_outlined, 'Reg. Number', vehicleNumber),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.category_outlined, 'Type', vehicleType),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.local_gas_station_outlined, 'Fuel Type', fuelType),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.calendar_today_outlined, 'Mfg. Year', year.toString()),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.airline_seat_recline_normal_outlined, 'Seating', seats.toString()),
                Divider(color: AppColors.borderSubtle2, height: 24),
                _infoRow(Icons.ac_unit_outlined, 'AC Available', acAvailable.toString()),
              ],
            ),
          ),
          const SizedBox(height: 24),

          Text('Settings', style: AppText.sectionTitle),
          const SizedBox(height: 12),
          Container(
            decoration: cardDecoration(bg: AppColors.surfaceAlt, radius: 24),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              children: [
                _themeToggleItem(),
                Divider(color: AppColors.borderSubtle, height: 1, indent: 16, endIndent: 16),
                _menuItem(context, Icons.edit_outlined, 'Edit Profile',
                    onTap: () async { await context.push('/profile/edit'); if (mounted) await _fetchData(); }),
                _menuItem(context, Icons.description_outlined, 'My Documents',
                    onTap: () => context.push('/profile/documents')),
                _menuItem(context, Icons.notifications_outlined, 'Notifications',
                    onTap: () => context.push('/profile/notifications')),
                _menuItem(context, Icons.support_agent, 'Help & Support',
                    onTap: () => context.push('/profile/help')),
                _menuItem(context, Icons.privacy_tip_outlined, 'Privacy Policy',
                    onTap: () => context.push('/profile/privacy')),
                _menuItem(
                  context,
                  Icons.delete_outline,
                  'Delete Account',
                  isDestructive: true,
                  onTap: () => _confirmDeleteAccount(context),
                ),
                _menuItem(
                  context,
                  Icons.logout,
                  'Log Out',
                  isDestructive: true,
                  showDivider: false,
                  onTap: () => _confirmLogout(context),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, color: AppColors.textMuted, size: 20),
        const SizedBox(width: 12),
        Expanded(
          child: Text(label, style: TextStyle(color: AppColors.textSecondary, fontSize: 14)),
        ),
        Text(value, style: TextStyle(color: AppColors.textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
      ],
    );
  }

  Widget _themeToggleItem() {
    final isDark = ThemeService.instance.isDarkMode;
    return Material(
      color: Colors.transparent,
      child: SwitchListTile(
        value: isDark,
        onChanged: (_) async {
          await ThemeService.instance.toggleTheme();
          if (mounted) setState(() {});
        },
        activeThumbColor: AppColors.gold,
        secondary: Icon(isDark ? Icons.dark_mode_outlined : Icons.light_mode_outlined,
            color: AppColors.textMuted, size: 22),
        title: Text('Dark Mode', style: TextStyle(color: AppColors.textPrimary, fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: Text(isDark ? 'On' : 'Off', style: TextStyle(color: AppColors.textFaint, fontSize: 12)),
      ),
    );
  }

  Widget _menuItem(
    BuildContext context,
    IconData icon,
    String label, {
    bool isDestructive = false,
    bool showDivider = true,
    VoidCallback? onTap,
  }) {
    final color = isDestructive ? AppColors.error : AppColors.textPrimary;
    return Column(
      children: [
        Material(
          color: Colors.transparent,
          child: ListTile(
            leading: Icon(icon, color: isDestructive ? AppColors.error : AppColors.textMuted, size: 22),
            title: Text(label, style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w600)),
            trailing: isDestructive
                ? null
                : Icon(Icons.chevron_right, color: AppColors.textFaint, size: 20),
            // Every settings row now has a real destination screen (Phase 8)
            // -- see the `context.push('/profile/...')` calls above.
            onTap: onTap ?? () {},
          ),
        ),
        if (showDivider) Divider(color: AppColors.borderSubtle, height: 1, indent: 16, endIndent: 16),
      ],
    );
  }

  void _confirmDeleteAccount(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surfaceAlt,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: AppColors.error, size: 24),
            const SizedBox(width: 8),
            Text(
              'Delete Account',
              style: TextStyle(
                color: AppColors.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Deleting your driver account will deactivate your profile and begin the process of permanently deleting your personal details, KYC documentation, and vehicle records after a 30-day processing window.',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13, height: 1.4),
            ),
            const SizedBox(height: 12),
            Text(
              'Tax and completed ride financial records may be retained as required by applicable laws.',
              style: TextStyle(color: AppColors.textMuted, fontSize: 12, height: 1.4),
            ),
            const SizedBox(height: 16),
            InkWell(
              onTap: () async {
                final uri = Uri.parse(AppLegalInfo.accountDeletionUrl);
                if (await canLaunchUrl(uri)) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              },
              child: const Text(
                'Open Public Account Deletion Web Portal →',
                style: TextStyle(
                  color: AppColors.gold,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('Cancel', style: TextStyle(color: AppColors.textMuted)),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Account deletion requested. Please complete your request on our deletion portal or email support.'),
                  backgroundColor: AppColors.error,
                  duration: Duration(seconds: 4),
                ),
              );
              final uri = Uri.parse(AppLegalInfo.accountDeletionUrl);
              if (await canLaunchUrl(uri)) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            child: const Text('Proceed to Portal'),
          ),
        ],
      ),
    );
  }

  /// Confirms before logging out, then clears the whole stack back to
  /// Login via `context.go` (same "home base" pattern used for the
  /// register-success and reset-password-success flows). No AuthService
  /// exists yet — this just navigates; see BACKEND_API_SPEC.md for where
  /// a real token-clear/sign-out call should go once auth is real.
  void _confirmLogout(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surfaceAlt,
        title: Text('Log Out', style: TextStyle(color: AppColors.textPrimary)),
        content: Text(
          'Are you sure you want to log out?',
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('Cancel', style: TextStyle(color: AppColors.textMuted)),
          ),
          TextButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await AuthService.clearAuth();
              if (context.mounted) context.go('/login');
            },
            child: const Text('Log Out', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
  }
}
