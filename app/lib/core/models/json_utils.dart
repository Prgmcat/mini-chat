int jsonInt(dynamic value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

Map<String, dynamic> jsonMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  return const <String, dynamic>{};
}

List<Map<String, dynamic>> jsonMapList(dynamic value) {
  if (value is List) {
    return value
        .whereType<Map>()
        .map((item) => jsonMap(item))
        .toList(growable: false);
  }
  return const <Map<String, dynamic>>[];
}

DateTime? jsonDate(dynamic value) {
  if (value is String) return DateTime.tryParse(value);
  return null;
}
