// lib/screens/booking/location_search_sheet.dart
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/data/places_service.dart';
import '../../core/services/auth_service.dart';

class LocationSearchResult {
  final String address;
  final LatLng latLng;

  const LocationSearchResult({required this.address, required this.latLng});
}

class LocationSearchSheet extends StatefulWidget {
  final String initialQuery;
  final String hintText;
  final LatLng? locationBias;

  const LocationSearchSheet({
    super.key,
    this.initialQuery = '',
    this.hintText = 'Where are you going?',
    this.locationBias,
  });

  @override
  State<LocationSearchSheet> createState() => _LocationSearchSheetState();
}

class _LocationSearchSheetState extends State<LocationSearchSheet> {
  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  
  List<PlaceSuggestion> _suggestions = [];
  bool _isSearching = false;
  String? _errorMsg;
  Timer? _debounce;
  final String _sessionToken = List.generate(32,
      (_) => Random.secure().nextInt(16).toRadixString(16)).join();
  int _queryGeneration = 0;
  List<PlaceSuggestion> _recent = [];
  String? _locationNotice;
  bool _gpsOff = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
    _focusNode.requestFocus();
    _loadRecent();
    _checkLocation();
    if (widget.initialQuery.isNotEmpty) {
      _onQueryChanged(widget.initialQuery);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _queryGeneration++;
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged(String query) {
    _debounce?.cancel();
    final generation = ++_queryGeneration;
    if (query.trim().isEmpty) {
      setState(() {
        _suggestions = [];
        _errorMsg = null;
        _isSearching = false;
      });
      return;
    }
    setState(() {
      _suggestions = [];
      _errorMsg = null;
      _isSearching = true;
    });
    
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() {
        _isSearching = true;
        _errorMsg = null;
      });
      
      try {
        final results = await PlacesService.autocomplete(query,
            bias: widget.locationBias, sessionToken: _sessionToken);
        if (!mounted || generation != _queryGeneration) return;
        setState(() {
          _suggestions = results;
          _isSearching = false;
          _errorMsg = results.isEmpty ? 'No places found for "$query"' : null;
        });
      } catch (error) {
        if (!mounted || generation != _queryGeneration) return;
        setState(() {
          _suggestions = [];
          _isSearching = false;
          _errorMsg = error.toString();
        });
      }
    });
  }

  Future<void> _onSuggestionTap(PlaceSuggestion suggestion) async {
    _debounce?.cancel();
    _queryGeneration++;
    setState(() => _isSearching = true);
    ResolvedPlace? resolved;
    try {
      resolved = await PlacesService.placeDetails(suggestion.placeId,
          sessionToken: _sessionToken);
    } catch (error) {
      if (mounted) setState(() => _errorMsg = error.toString());
    }
    if (!mounted) return;
    setState(() => _isSearching = false);

    if (resolved == null) {
      return;
    }
    _saveRecent(suggestion);

    Navigator.of(context).pop(LocationSearchResult(
      address: resolved.address.isNotEmpty ? resolved.address : suggestion.fullText,
      latLng: resolved.latLng,
    ));
  }

  Future<void> _loadRecent() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(await _recentKey());
    if (raw == null) return;
    try {
      final items = (jsonDecode(raw) as List).whereType<Map>().map((item) =>
          PlaceSuggestion(placeId: item['id'].toString(),
              mainText: item['name'].toString(),
              secondaryText: item['address'].toString())).toList();
      if (mounted) setState(() => _recent = items);
    } catch (_) {}
  }

  Future<void> _saveRecent(PlaceSuggestion suggestion) async {
    final items = [suggestion,
      ..._recent.where((item) => item.placeId != suggestion.placeId)].take(5).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(await _recentKey(), jsonEncode(items.map((item) => {
      'id': item.placeId, 'name': item.mainText, 'address': item.secondaryText,
    }).toList()));
  }

  Future<String> _recentKey() async =>
      'recent_places_v1_${await AuthService.getUserId() ?? 'guest'}';

  Future<void> _checkLocation() async {
    if (widget.locationBias != null) return;
    final enabled = await Geolocator.isLocationServiceEnabled();
    final permission = await Geolocator.checkPermission();
    if (!mounted) return;
    if (!enabled || permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      _gpsOff = !enabled;
      setState(() => _locationNotice = enabled
          ? 'Location permission is off. Search still works, but nearby results may be less relevant.'
          : 'Device location is off. Search still works, but nearby results may be less relevant.');
    }
  }



  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final hasQuery = _controller.text.trim().isNotEmpty;
    
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Handle bar
            const SizedBox(height: 12),
            Center(
              child: Container(
                width: 40,
                height: 5,
                decoration: BoxDecoration(
                  color: colors.divider,
                  borderRadius: BorderRadius.circular(2.5),
                ),
              ),
            ),
            const SizedBox(height: 16),
            
            // Search Input Header
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(Icons.arrow_back, color: colors.textPrimary),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      decoration: BoxDecoration(
                        color: colors.inputFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.inputBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.search, color: colors.textSecondary, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _controller,
                              focusNode: _focusNode,
                              onChanged: _onQueryChanged,
                              style: AppTextStyles.body.copyWith(color: colors.textPrimary),
                              decoration: InputDecoration(
                                hintText: widget.hintText,
                                hintStyle: AppTextStyles.bodySecondary.copyWith(color: colors.textSecondary),
                                border: InputBorder.none,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(vertical: 14),
                              ),
                            ),
                          ),
                          if (hasQuery)
                            GestureDetector(
                              onTap: () {
                                _controller.clear();
                                _onQueryChanged('');
                              },
                              child: Icon(Icons.close, color: colors.textSecondary, size: 20),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            
            if (_isSearching)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(color: AppColors.primaryGold, minHeight: 2),
              )
            else
              const SizedBox(height: 10),

            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                children: [


                  // Initial State: Popular/Recent Destinations
                  if (_locationNotice != null)
                    ListTile(
                      leading: Icon(Icons.location_off_outlined, color: colors.textSecondary),
                      title: Text(_locationNotice!, style: AppTextStyles.caption),
                      trailing: TextButton(onPressed: _gpsOff
                          ? Geolocator.openLocationSettings : Geolocator.openAppSettings,
                          child: const Text('Settings')),
                    ),
                  if (!hasQuery && _recent.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16, left: 8),
                      child: Text(
                        'Recent Searches',
                        style: AppTextStyles.subtitle.copyWith(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    ..._recent.map((p) => _buildSuggestionTile(p, colors)),
                  ],
                  if (!hasQuery && _recent.isEmpty)
                    Padding(padding: const EdgeInsets.all(16),
                      child: Text('Search for a pickup or destination',
                        style: AppTextStyles.bodySecondary.copyWith(color: colors.textSecondary))),

                  // Search Results
                  if (hasQuery && _suggestions.isNotEmpty)
                    ..._suggestions.map((p) => _buildSuggestionTile(p, colors)),

                  // Error / Empty State
                  if (hasQuery && !_isSearching && _errorMsg != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 32),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(Icons.location_off_outlined, size: 48, color: colors.textSecondary),
                            const SizedBox(height: 16),
                            Text(_errorMsg!, style: AppTextStyles.bodySecondary.copyWith(color: colors.textSecondary)),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (hasQuery && _suggestions.isNotEmpty)
              Padding(padding: const EdgeInsets.only(bottom: 8),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Image.asset('assets/images/gooogle_logo.png', width: 18, height: 18),
                  const SizedBox(width: 5),
                  Text('Google', style: AppTextStyles.caption.copyWith(
                    color: colors.textSecondary, fontWeight: FontWeight.w600)),
                ])),
          ],
        ),
      ),
    );
  }

  Widget _buildSuggestionTile(PlaceSuggestion suggestion, AppColorPalette colors) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 4),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: colors.inputFill, shape: BoxShape.circle, border: Border.all(color: colors.divider)),
        child: const Icon(Icons.location_on_outlined, color: AppColors.primaryGold, size: 18),
      ),
      title: Text(suggestion.mainText, style: AppTextStyles.body.copyWith(color: colors.textPrimary, fontWeight: FontWeight.w600)),
      subtitle: suggestion.secondaryText.isNotEmpty || suggestion.distanceMeters != null
          ? Text('${suggestion.secondaryText}${suggestion.distanceMeters == null ? '' : ' · ${_distance(suggestion.distanceMeters!)} away'}',
              style: AppTextStyles.caption.copyWith(color: colors.textSecondary))
          : null,
      onTap: () => _onSuggestionTap(suggestion),
    );
  }

  String _distance(int meters) => meters < 1000 ? '$meters m' : '${(meters / 1000).toStringAsFixed(1)} km';
}

Future<LocationSearchResult?> showLocationSearchSheet(BuildContext context, {String initialQuery = '', String hintText = 'Where are you going?', LatLng? locationBias}) {
  return showModalBottomSheet<LocationSearchResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    useSafeArea: true,
    builder: (context) => LocationSearchSheet(initialQuery: initialQuery, hintText: hintText, locationBias: locationBias),
  );
}
