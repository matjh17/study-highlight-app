import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import 'api/study_server_api.dart';

class ApiTestScreen extends StatefulWidget {
  const ApiTestScreen({super.key});

  @override
  State<ApiTestScreen> createState() => _ApiTestScreenState();
}

class _ApiTestScreenState extends State<ApiTestScreen> {
  final api = StudyServerApi("http://10.0.2.2:8000");
  final player = AudioPlayer();

  bool? healthOk;
  bool loading = false;

  // summarize 결과를 쌓는 리스트
  final List<Map<String, dynamic>> notes = [];

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  Future<void> _runHealth() async {
    setState(() => loading = true);
    try {
      final ok = await api.health();
      setState(() => healthOk = ok);
    } catch (_) {
      setState(() => healthOk = false);
    } finally {
      setState(() => loading = false);
    }
  }

  Future<void> _runSummarize() async {
    setState(() => loading = true);
    try {
      final res = await api.summarize(
        text: "운전자 부주의 행동 감지 AI는 졸음, 하품, 말하기 등을 실시간으로 분류한다.",
        tag: "review",
        page: 1,
      );
      setState(() => notes.insert(0, res));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Summarize 실패: $e")),
      );
    } finally {
      setState(() => loading = false);
    }
  }

  Future<void> _playTtsForNote(int index) async {
    final n = notes[index];
    final summary = (n['summary'] ?? '').toString().trim();
    if (summary.isEmpty) return;

    setState(() => loading = true);

    try {
      final res = await api.tts(text: summary);
      final url = res['audio_url']?.toString() ?? '';

      if (url.isEmpty) {
        throw Exception("audio_url이 비어있음");
      }

      await player.setUrl(url);
      await player.play();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("TTS 재생 실패: $e")),
      );
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _stopAudio() async {
    await player.stop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Study Highlight API 테스트"),
        actions: [
          IconButton(
            onPressed: _stopAudio,
            icon: const Icon(Icons.stop),
            tooltip: "정지",
          ),
        ],
      ),
      body: Column(
        children: [
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: loading ? null : _runHealth,
                    child: const Text("Health"),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    onPressed: loading ? null : _runSummarize,
                    child: const Text("Summarize"),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (healthOk != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Icon(healthOk == true ? Icons.check_circle : Icons.error),
                  const SizedBox(width: 8),
                  Text(healthOk == true ? "서버 연결 성공" : "서버 연결 실패"),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: notes.length,
              itemBuilder: (context, i) {
                final n = notes[i];
                final tag = (n['tag'] ?? '').toString();
                final page = (n['page'] ?? '').toString();
                final summary = (n['summary'] ?? '').toString();

                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              "p.$page",
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(width: 8),
                            if (tag.isNotEmpty) Text(tag),
                            const Spacer(),
                            IconButton(
                              onPressed: loading ? null : () => _playTtsForNote(i),
                              icon: const Icon(Icons.play_arrow),
                              tooltip: "요약 TTS 재생",
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(summary),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
