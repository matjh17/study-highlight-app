import 'dart:convert';
import 'package:http/http.dart' as http;

/// FastAPI 서버 통신 전용 클래스
class StudyServerApi {
  final String baseUrl;
  StudyServerApi(this.baseUrl);

  Uri _u(String path) => Uri.parse('$baseUrl$path');

  // 에뮬레이터용 URL 보정
  String _fixUrl(String url) {
    return url
        .replaceFirst("127.0.0.1", "10.0.2.2")
        .replaceFirst("localhost", "10.0.2.2");
  }

  Future<bool> health() async {
    final res = await http.get(_u('/health'));
    if (res.statusCode != 200) return false;
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return json['ok'] == true;
  }

  Future<Map<String, dynamic>> summarize({
    required String text,
    required String tag,
    required int page,
  }) async {
    final res = await http.post(
      _u('/summarize'),
      headers: {'Content-Type': 'application/json; charset=utf-8'},
      body: jsonEncode({'text': text, 'tag': tag, 'page': page}),
    );

    if (res.statusCode != 200) {
      throw Exception('summarize failed: ${res.body}');
    }

    return jsonDecode(utf8.decode(res.bodyBytes))
    as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> tts({
    required String text,
    String voice = 'alloy',
    String format = 'mp3',
  }) async {
    final res = await http.post(
      _u('/tts'),
      headers: {'Content-Type': 'application/json; charset=utf-8'},
      body: jsonEncode({'text': text, 'voice': voice, 'format': format}),
    );

    if (res.statusCode != 200) {
      throw Exception('tts failed: ${res.body}');
    }

    final json = jsonDecode(utf8.decode(res.bodyBytes))
    as Map<String, dynamic>;

    if (json['audio_url'] is String) {
      json['audio_url'] = _fixUrl(json['audio_url']);
    }

    return json;
  }

  Future<Map<String, dynamic>> video({
    required String text,
    String voice = 'alloy',
    int secondsPerSlide = 4,
  }) async {
    final res = await http.post(
      _u('/video'),
      headers: {'Content-Type': 'application/json; charset=utf-8'},
      body: jsonEncode({
        'text': text,
        'voice': voice,
        'seconds_per_slide': secondsPerSlide,
      }),
    );

    if (res.statusCode != 200) {
      throw Exception('video failed: ${res.body}');
    }

    final json = jsonDecode(utf8.decode(res.bodyBytes))
    as Map<String, dynamic>;

    if (json['audio_url'] is String) {
      json['audio_url'] = _fixUrl(json['audio_url']);
    }
    if (json['video_url'] is String) {
      json['video_url'] = _fixUrl(json['video_url']);
    }

    return json;
  }
}
