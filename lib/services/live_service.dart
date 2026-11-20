import 'dart:convert';
import 'package:wecoop_app/config/api_config.dart';
import 'package:wecoop_app/services/http_client_service.dart';

class LivePublicMeta {
  final String slug;
  final String title;
  final String status;
  final List<Map<String, dynamic>> languages;
  final int seatsLeft;
  final int maxParticipants;
  final bool audioTranslationAllowed;
  final String privacyNotice;

  LivePublicMeta({
    required this.slug,
    required this.title,
    required this.status,
    required this.languages,
    required this.seatsLeft,
    required this.maxParticipants,
    required this.audioTranslationAllowed,
    required this.privacyNotice,
  });

  factory LivePublicMeta.fromJson(Map<String, dynamic> j) => LivePublicMeta(
        slug: j['slug']?.toString() ?? '',
        title: j['title']?.toString() ?? '',
        status: j['status']?.toString() ?? '',
        languages: (j['languages'] as List? ?? [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList(),
        seatsLeft: (j['seats_left'] as num?)?.toInt() ?? 0,
        maxParticipants: (j['max_participants'] as num?)?.toInt() ?? 50,
        audioTranslationAllowed: j['audio_translation_allowed'] == true,
        privacyNotice: j['privacy_notice']?.toString() ?? '',
      );
}

class LiveService {
  Future<LivePublicMeta> publicMeta(String slug, String invite) async {
    final uri = Uri.parse('${ApiConfig.baseUrl}/live/public/$slug')
        .replace(queryParameters: {'k': invite});
    final res = await HttpClientService.get(uri);
    if (res.statusCode >= 400) {
      throw Exception(_err(res.body));
    }
    return LivePublicMeta.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> join({
    required String slug,
    required String invite,
    required String displayName,
    required String language,
    required bool privacyAccepted,
    bool audioTranslation = false,
  }) async {
    final uri = Uri.parse('${ApiConfig.baseUrl}/live/public/$slug/join');
    final res = await HttpClientService.post(
      uri,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'k': invite,
        'display_name': displayName,
        'language': language,
        'privacy_accepted': privacyAccepted,
        'audio_translation_enabled': audioTranslation,
      }),
    );
    if (res.statusCode >= 400) {
      throw Exception(_err(res.body));
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  String _err(String body) {
    try {
      final j = jsonDecode(body) as Map<String, dynamic>;
      return j['message']?.toString() ?? 'Errore Live';
    } catch (_) {
      return 'Errore Live';
    }
  }
}
