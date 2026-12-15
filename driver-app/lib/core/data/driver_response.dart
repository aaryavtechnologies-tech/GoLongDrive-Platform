import 'dart:convert';

String driverFailure(int status, String body, {required String action}) {
  switch (status) {
    case 401:
      return 'Your session expired. Please sign in again.';
    case 403:
      return 'Your account cannot access this feature. Contact support.';
    case 429:
      return 'Too many requests. Please wait a few minutes and try again.';
    case 400:
    case 404:
    case 409:
    case 422:
      try {
        final error = jsonDecode(body);
        final message = error is Map ? error['message'] : null;
        if (message is String &&
            message.trim().isNotEmpty &&
            message.length <= 200) {
          return message;
        }
      } on FormatException {
        // A proxy may send HTML instead of JSON.
      }
  }
  return 'Could not $action (HTTP $status). Please try again.';
}

Map<String, dynamic> parseEarnings(String body) {
  final response = jsonDecode(body);
  final data = response is Map ? response['data'] : null;
  if (data is! Map<String, dynamic> || response['success'] == false) {
    throw const FormatException('Invalid dashboard');
  }
  double number(dynamic value) {
    final parsed = double.tryParse(value.toString());
    if (parsed == null || !parsed.isFinite) {
      throw const FormatException('Invalid earnings value');
    }
    return parsed;
  }

  for (final key in ['wallet', 'today', 'lifetime']) {
    final section = data[key];
    if (section is! Map) {
      throw const FormatException('Missing dashboard section');
    }
    for (final field in section.keys) {
      if (section[field] != null &&
          const {
            'balance',
            'pendingPayouts',
            'earnings',
            'distanceKm',
            'ridesCount',
            'hoursOnline',
            'totalEarnings',
            'netEarnings',
            'commissionPaid'
          }.contains(field)) {
        section[field] = number(section[field]);
      }
    }
  }
  if (data['wallet']['balance'] == null) {
    throw const FormatException('Missing balance');
  }
  for (final key in ['thisWeek', 'thisMonth']) {
    if (data[key] != null) data[key] = number(data[key]);
  }
  for (final key in ['distanceGraph', 'recentTransactions']) {
    final rows = data[key] ?? [];
    if (rows is! List) throw const FormatException('Invalid dashboard list');
    final field = key == 'distanceGraph' ? 'distanceKm' : 'amount';
    for (final row in rows) {
      if (row is! Map) throw const FormatException('Invalid dashboard row');
      row[field] = number(row[field] ?? 0);
    }
  }
  return data;
}
