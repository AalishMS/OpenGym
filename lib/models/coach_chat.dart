/// One conversation with the Coach, as kept on this device. Never synced, and
/// not in a backup.
class CoachChat {
  final String id;

  /// A chat belongs to the split it was about: its proposals name that
  /// split's plans.
  final String splitId;

  /// The question that started it.
  final String title;
  final DateTime updatedAt;

  /// The lines of the chat as `CoachEntry` writes them.
  final List<Map<String, dynamic>> entries;

  CoachChat({
    required this.id,
    required this.splitId,
    required this.title,
    required this.updatedAt,
    required List<Map<String, dynamic>> entries,
  }) : entries = List.unmodifiable(entries);

  Map<String, dynamic> toJson() => {
    'id': id,
    'splitId': splitId,
    'title': title,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'entries': entries,
  };

  /// Null for anything that isn't a chat.
  static CoachChat? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = json['id'];
    final splitId = json['splitId'];
    final title = json['title'];
    final updatedAt = DateTime.tryParse('${json['updatedAt']}');
    final entries = json['entries'];
    if (id is! String ||
        splitId is! String ||
        title is! String ||
        updatedAt == null ||
        entries is! List) {
      return null;
    }
    return CoachChat(
      id: id,
      splitId: splitId,
      title: title,
      updatedAt: updatedAt.toLocal(),
      entries: [...entries.whereType<Map<String, dynamic>>()],
    );
  }
}
