import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_pdfview/flutter_pdfview.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const StudyHighlightApp());
}

class StudyHighlightApp extends StatelessWidget {
  const StudyHighlightApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: "Study Highlight PDF",
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  Future<void> _openPdf(BuildContext context) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );

    if (result == null || result.files.single.path == null) return;

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PdfStudyScreen(path: result.files.single.path!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Study Highlight PDF")),
      body: Center(
        child: ElevatedButton(
          onPressed: () => _openPdf(context),
          child: const Text("PDF 열기"),
        ),
      ),
    );
  }
}

enum ToolMode { pen, highlighter, eraser }

class PromptProfile {
  final String name;
  final String mode;
  String prompt;
  PromptProfile({
    required this.name,
    required this.mode,
    this.prompt = "",
  });
}

class StrokePoint {
  final Offset n;
  final double w;
  StrokePoint(this.n, this.w);
}

class Stroke {
  final int page;
  final List<StrokePoint> points;
  final Color color;
  final double width;
  final bool isHighlighter;
  Stroke({
    required this.page,
    required this.points,
    required this.color,
    required this.width,
    required this.isHighlighter,
  });
}

class NormRect {
  final double left;
  final double top;
  final double right;
  final double bottom;
  const NormRect(this.left, this.top, this.right, this.bottom);

  NormRect clamp01() {
    double c(double v) => v.clamp(0.0, 1.0);
    return NormRect(c(left), c(top), c(right), c(bottom));
  }

  NormRect inflate(double dx, double dy) {
    return NormRect(left - dx, top - dy, right + dx, bottom + dy).clamp01();
  }

  bool overlapsOrNear(NormRect other, double near) {
    final aL = left - near;
    final aT = top - near;
    final aR = right + near;
    final aB = bottom + near;

    final bL = other.left;
    final bT = other.top;
    final bR = other.right;
    final bB = other.bottom;

    final intersects = !(aR < bL || aL > bR || aB < bT || aT > bB);
    return intersects;
  }

  NormRect union(NormRect other) {
    return NormRect(
      math.min(left, other.left),
      math.min(top, other.top),
      math.max(right, other.right),
      math.max(bottom, other.bottom),
    ).clamp01();
  }

  Map<String, double> toJson() => {
    "left": left,
    "top": top,
    "right": right,
    "bottom": bottom,
  };
}

class MaterialBox {
  final String id;
  final int page;
  final NormRect rect;
  final Color color;
  final String mode;
  final String? userPrompt;
  MaterialBox({
    required this.id,
    required this.page,
    required this.rect,
    required this.color,
    required this.mode,
    this.userPrompt,
  });
}

class StoryItem {
  final String id;
  final int page;
  final DateTime createdAt;
  final String title;
  final String text;

  StoryItem({
    required this.id,
    required this.page,
    required this.createdAt,
    required this.title,
    required this.text,
  });
}

class PdfStudyScreen extends StatefulWidget {
  final String path;
  const PdfStudyScreen({super.key, required this.path});

  @override
  State<PdfStudyScreen> createState() => _PdfStudyScreenState();
}

class _PdfStudyScreenState extends State<PdfStudyScreen> {
  final String serverBase = "http://10.0.2.2:8000";

  final GlobalKey _captureKey = GlobalKey();

  ToolMode _tool = ToolMode.highlighter;
  Color _currentColor = Colors.yellow;
  double _strokeWidth = 10;

  int _currentPage = 0;
  int _totalPages = 0;
  bool _pdfReady = false;

  bool _aiLoading = false;
  String _aiResult = "";

  bool _allowFingerDraw = false;
  bool _panelCollapsed = false;

  final List<PromptProfile> _profiles = [
    PromptProfile(name: "노랑 복습", mode: "review"),
    PromptProfile(name: "보라 심화", mode: "deep"),
    PromptProfile(name: "하늘 예시", mode: "examples"),
    PromptProfile(name: "핑크 퀴즈", mode: "quiz"),
    PromptProfile(
      name: "초록 커스텀",
      mode: "custom",
      prompt: "이 텍스트로 학습 노트를 스토리 형식으로 만들어줘",
    ),
  ];

  final List<Stroke> _strokes = [];
  Stroke? _activeStroke;

  bool _selectMode = false;
  bool _overlayVisible = true;

  List<MaterialBox> _materials = [];
  final Set<String> _selectedMaterialIds = {};

  final TextEditingController _noteCtrl = TextEditingController();
  Size _lastCanvasSize = const Size(1, 1);

  final List<StoryItem> _stories = [];
  final Set<String> _readStoryIds = {};
  bool _storyDockExpanded = true;

  // 추가: 그리는 동안 PDF 제스처 잠금
  bool _lockPdfGestures = false;

  // 추가: 형광펜 2초 롱프레스 직선 모드
  Timer? _straightTimer;
  bool _straightLineMode = false;
  Offset? _straightStartNorm;

  bool _isDrawingPointer(PointerDeviceKind kind) {
    if (kind == PointerDeviceKind.stylus || kind == PointerDeviceKind.invertedStylus) {
      return true;
    }
    if (_allowFingerDraw) {
      return kind == PointerDeviceKind.touch || kind == PointerDeviceKind.mouse;
    }
    return false;
  }

  PromptProfile _profileFromColor(Color c) {
    if (c == Colors.yellow) return _profiles[0];
    if (c == const Color(0xFF8E6CEF)) return _profiles[1];
    if (c == const Color(0xFF4FC3F7)) return _profiles[2];
    if (c == const Color(0xFFFF6FAE)) return _profiles[3];
    if (c == const Color(0xFF5EE272)) return _profiles[4];
    return _profiles[0];
  }

  String _makeId() {
    final t = DateTime.now().microsecondsSinceEpoch;
    final r = math.Random().nextInt(999999);
    return "${t}_$r";
  }

  String _extractTitle(String storyText) {
    final lines = storyText.split('\n').map((e) => e.trim()).toList();
    for (final l in lines) {
      if (l.isNotEmpty && l != "---") {
        return l.length > 22 ? "${l.substring(0, 22)}..." : l;
      }
    }
    return "스토리";
  }

  void _openPromptSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) {
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                "형광펜 프롬프트 설정",
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              ..._profiles.map((p) {
                final isCustom = p.mode == "custom";
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.black12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "${p.name} (mode: ${p.mode})",
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      if (isCustom)
                        TextField(
                          controller: TextEditingController(text: p.prompt),
                          maxLines: 4,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                            hintText: "커스텀 프롬프트를 입력",
                          ),
                          onChanged: (v) => p.prompt = v,
                        )
                      else
                        const Text("이 모드는 서버 템플릿으로 생성됩니다."),
                    ],
                  ),
                );
              }),
              ElevatedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("닫기"),
              ),
            ],
          ),
        );
      },
    );
  }

  void _clearPage() {
    setState(() {
      _strokes.removeWhere((s) => s.page == _currentPage);
      _aiResult = "";
      _selectMode = false;
      _materials = [];
      _selectedMaterialIds.clear();
    });
  }

  void _undo() {
    for (int i = _strokes.length - 1; i >= 0; i--) {
      if (_strokes[i].page == _currentPage) {
        setState(() => _strokes.removeAt(i));
        return;
      }
    }
  }

  Offset _toNorm(Offset local, Size size) {
    final dx = (local.dx / size.width).clamp(0.0, 1.0);
    final dy = (local.dy / size.height).clamp(0.0, 1.0);
    return Offset(dx, dy);
  }

  Offset _toPx(Offset n, Size size) => Offset(n.dx * size.width, n.dy * size.height);

  void _onPointerCancel() {
    _straightTimer?.cancel();
    _straightTimer = null;
    _straightLineMode = false;
    _straightStartNorm = null;

    if (_lockPdfGestures) {
      setState(() => _lockPdfGestures = false);
    }
  }

  void _onPointerDown(PointerDownEvent e, Size size) {
    if (!_isDrawingPointer(e.kind)) return;

    // 선택 모드면 PDF 제스처 잠금만 걸어두고 탭 선택은 GestureDetector가 처리
    if (_selectMode) {
      if (!_lockPdfGestures) {
        setState(() => _lockPdfGestures = true);
      }
      return;
    }

    // 그리기 시작하면 PDF 제스처 잠금
    if (!_lockPdfGestures) {
      setState(() => _lockPdfGestures = true);
    }

    // 직선 모드 초기화
    _straightTimer?.cancel();
    _straightTimer = null;
    _straightLineMode = false;
    _straightStartNorm = null;

    if (_tool == ToolMode.pen || _tool == ToolMode.highlighter) {
      final isH = _tool == ToolMode.highlighter;

      final startNorm = _toNorm(e.localPosition, size);
      final stroke = Stroke(
        page: _currentPage,
        points: [StrokePoint(startNorm, _strokeWidth)],
        color: _currentColor,
        width: _strokeWidth,
        isHighlighter: isH,
      );

      setState(() => _activeStroke = stroke);

      // 형광펜이면 2초 롱프레스 후 직선 모드로 전환
      if (_tool == ToolMode.highlighter) {
        _straightStartNorm = startNorm;
        _straightTimer = Timer(const Duration(seconds: 2), () {
          if (!mounted) return;
          if (_activeStroke != null && _tool == ToolMode.highlighter) {
            setState(() => _straightLineMode = true);
          }
        });
      }
      return;
    }

    if (_tool == ToolMode.eraser) {
      _eraseAt(e.localPosition, size);
      return;
    }
  }

  void _onPointerMove(PointerMoveEvent e, Size size) {
    if (!_isDrawingPointer(e.kind)) return;
    if (_selectMode) return;

    if (_tool == ToolMode.pen || _tool == ToolMode.highlighter) {
      if (_activeStroke == null) return;

      final curNorm = _toNorm(e.localPosition, size);

      // 롱프레스 전에 많이 움직이면 직선 모드 타이머 취소
      if (_straightTimer != null && !_straightLineMode && _straightStartNorm != null) {
        final d = (curNorm - _straightStartNorm!).distance;
        if (d > 0.01) {
          _straightTimer?.cancel();
          _straightTimer = null;
        }
      }

      // 직선 모드면 시작점과 현재점만 유지
      if (_tool == ToolMode.highlighter && _straightLineMode && _straightStartNorm != null) {
        setState(() {
          _activeStroke!.points
            ..clear()
            ..add(StrokePoint(_straightStartNorm!, _strokeWidth))
            ..add(StrokePoint(curNorm, _strokeWidth));
        });
      } else {
        setState(() {
          _activeStroke!.points.add(StrokePoint(curNorm, _strokeWidth));
        });
      }
      return;
    }

    if (_tool == ToolMode.eraser) {
      _eraseAt(e.localPosition, size);
      return;
    }
  }

  void _onPointerUp(PointerUpEvent e, Size size) {
    _straightTimer?.cancel();
    _straightTimer = null;
    _straightLineMode = false;
    _straightStartNorm = null;

    if (_selectMode) {
      if (_lockPdfGestures) setState(() => _lockPdfGestures = false);
      return;
    }

    if (_tool == ToolMode.pen || _tool == ToolMode.highlighter) {
      if (_activeStroke != null) {
        setState(() {
          _strokes.add(_activeStroke!);
          _activeStroke = null;
        });
      }
      if (_lockPdfGestures) setState(() => _lockPdfGestures = false);
      return;
    }

    if (_tool == ToolMode.eraser) {
      if (_lockPdfGestures) setState(() => _lockPdfGestures = false);
      return;
    }

    if (_lockPdfGestures) setState(() => _lockPdfGestures = false);
  }

  void _eraseAt(Offset p, Size size) {
    const eraseRadius = 18.0;
    for (int i = _strokes.length - 1; i >= 0; i--) {
      final s = _strokes[i];
      if (s.page != _currentPage) continue;
      for (final pt in s.points) {
        final px = _toPx(pt.n, size);
        if ((px - p).distance <= eraseRadius) {
          setState(() => _strokes.removeAt(i));
          return;
        }
      }
    }
  }

  List<MaterialBox> _buildMaterialsForCurrentPage(Size size) {
    final pageStrokes = _strokes.where((s) => s.page == _currentPage && s.isHighlighter).toList();
    if (pageStrokes.isEmpty) return [];

    final Map<Color, List<NormRect>> rectsByColor = {};
    for (final s in pageStrokes) {
      double minX = 1, minY = 1, maxX = 0, maxY = 0;
      for (final pt in s.points) {
        minX = math.min(minX, pt.n.dx);
        minY = math.min(minY, pt.n.dy);
        maxX = math.max(maxX, pt.n.dx);
        maxY = math.max(maxY, pt.n.dy);
      }

      var r = NormRect(minX, minY, maxX, maxY).clamp01();
      final mx = (14 / size.width).clamp(0.0, 0.05);
      final my = (10 / size.height).clamp(0.0, 0.05);
      r = r.inflate(mx, my);

      rectsByColor.putIfAbsent(s.color, () => []);
      rectsByColor[s.color]!.add(r);
    }

    final List<MaterialBox> out = [];
    rectsByColor.forEach((color, rects) {
      final merged = _mergeRects(rects, near: 0.01);
      final profile = _profileFromColor(color);
      final mode = profile.mode;
      final userPrompt = (mode == "custom") ? profile.prompt : null;

      for (final r in merged) {
        out.add(
          MaterialBox(
            id: _makeId(),
            page: _currentPage,
            rect: r,
            color: color,
            mode: mode,
            userPrompt: userPrompt,
          ),
        );
      }
    });

    out.sort((a, b) {
      final ta = a.rect.top;
      final tb = b.rect.top;
      if ((ta - tb).abs() > 0.0001) return ta.compareTo(tb);
      return a.rect.left.compareTo(b.rect.left);
    });

    return out;
  }

  List<NormRect> _mergeRects(List<NormRect> rects, {required double near}) {
    if (rects.isEmpty) return [];
    final List<NormRect> working = [...rects];
    bool changed = true;

    while (changed) {
      changed = false;
      for (int i = 0; i < working.length; i++) {
        for (int j = i + 1; j < working.length; j++) {
          if (working[i].overlapsOrNear(working[j], near)) {
            final u = working[i].union(working[j]);
            working.removeAt(j);
            working[i] = u;
            changed = true;
            break;
          }
        }
        if (changed) break;
      }
    }
    return working;
  }

  void _enterSelectMode() {
    final materials = _buildMaterialsForCurrentPage(_lastCanvasSize);
    if (materials.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("현재 페이지에 형광펜 재료가 없습니다")),
      );
      return;
    }

    setState(() {
      _selectMode = true;
      _materials = materials;
      _selectedMaterialIds.clear();
    });
  }

  void _selectAll() {
    setState(() {
      _selectedMaterialIds.clear();
      for (final m in _materials) {
        _selectedMaterialIds.add(m.id);
      }
    });
  }

  void _clearSelection() {
    setState(() => _selectedMaterialIds.clear());
  }

  void _exitSelectMode() {
    setState(() {
      _selectMode = false;
      _materials = [];
      _selectedMaterialIds.clear();
    });
  }

  void _toggleMaterialAt(Offset p, Size size) {
    for (int i = _materials.length - 1; i >= 0; i--) {
      final m = _materials[i];
      if (m.page != _currentPage) continue;

      final rectPx = Rect.fromLTRB(
        m.rect.left * size.width,
        m.rect.top * size.height,
        m.rect.right * size.width,
        m.rect.bottom * size.height,
      );

      if (rectPx.contains(p)) {
        setState(() {
          if (_selectedMaterialIds.contains(m.id)) {
            _selectedMaterialIds.remove(m.id);
          } else {
            _selectedMaterialIds.add(m.id);
          }
        });
        return;
      }
    }
  }

  Future<Uint8List?> _capturePdfAreaPng() async {
    try {
      final boundary = _captureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final img = await boundary.toImage(pixelRatio: 2);
      final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return null;
      return byteData.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  Future<void> _createStoryFromSelection() async {
    if (_selectedMaterialIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("선택된 재료가 없습니다")),
      );
      return;
    }

    final picked = _materials.where((m) => _selectedMaterialIds.contains(m.id)).toList();
    if (picked.isEmpty) return;

    setState(() {
      _aiLoading = true;
      _aiResult = "";
    });

    setState(() => _overlayVisible = false);
    await WidgetsBinding.instance.endOfFrame;
    final png = await _capturePdfAreaPng();
    setState(() => _overlayVisible = true);

    if (png == null) {
      setState(() {
        _aiLoading = false;
        _aiResult = "캡처 실패: 플랫폼 뷰 캡처가 막혀 있을 수 있습니다";
      });
      return;
    }

    final b64 = base64Encode(png);
    final body = {
      "page": _currentPage,
      "page_image_base64": "data:image/png;base64,$b64",
      "note_text": _noteCtrl.text,
      "ocr_lang": "eng+kor",
      "materials": picked.map((m) {
        return {
          "rect": m.rect.toJson(),
          "mode": m.mode,
          "user_prompt": m.userPrompt,
        };
      }).toList(),
      "extra": {
        "source": "selection_mode",
        "page": _currentPage,
      }
    };

    try {
      final res = await http.post(
        Uri.parse("$serverBase/ai/story"),
        headers: {"Content-Type": "application/json"},
        body: jsonEncode(body),
      );

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final out = (data["result"] ?? "").toString();

        setState(() => _aiResult = out);

        final item = StoryItem(
          id: _makeId(),
          page: _currentPage,
          createdAt: DateTime.now(),
          title: _extractTitle(out),
          text: out.isEmpty ? "결과를 생성하지 못했습니다." : out,
        );
        setState(() {
          _stories.insert(0, item);
          _storyDockExpanded = true;
        });

        _exitSelectMode();

        if (mounted) _openStoryViewerAt(0);
      } else {
        setState(() => _aiResult = "서버 오류: ${res.statusCode}\n${res.body}");
      }
    } catch (e) {
      setState(() => _aiResult = "연결 실패: $e");
    } finally {
      setState(() => _aiLoading = false);
    }
  }

  Future<void> _openStoryViewerAt(int index) async {
    if (_stories.isEmpty) return;
    final safeIndex = index.clamp(0, _stories.length - 1);

    await Navigator.push<String>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => StoryViewer(
          stories: _stories,
          startIndex: safeIndex,
          onMarkRead: (id) {
            _readStoryIds.add(id);
          },
        ),
      ),
    );

    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _straightTimer?.cancel();
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rightWidth = _panelCollapsed ? 44.0 : 380.0;

    return Scaffold(
      appBar: AppBar(
        title: const Text("Study Highlight PDF"),
        actions: [
          IconButton(
            onPressed: _openPromptSettings,
            icon: const Icon(Icons.settings),
            tooltip: "프롬프트 설정",
          ),
          IconButton(
            onPressed: _undo,
            icon: const Icon(Icons.undo),
            tooltip: "되돌리기",
          ),
          IconButton(
            onPressed: _clearPage,
            icon: const Icon(Icons.delete_outline),
            tooltip: "현재 페이지 초기화",
          ),
        ],
      ),
      body: Row(
        children: [
          Expanded(
            child: Column(
              children: [
                _buildToolBar(),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final size = Size(constraints.maxWidth, constraints.maxHeight);
                      _lastCanvasSize = size;

                      return Listener(
                        onPointerDown: (e) => _onPointerDown(e, size),
                        onPointerMove: (e) => _onPointerMove(e, size),
                        onPointerUp: (e) => _onPointerUp(e, size),
                        onPointerCancel: (e) => _onPointerCancel(),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (d) {
                            if (_selectMode) _toggleMaterialAt(d.localPosition, size);
                          },
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              RepaintBoundary(
                                key: _captureKey,
                                child: IgnorePointer(
                                  ignoring: _lockPdfGestures || _selectMode,
                                  child: PDFView(
                                    filePath: widget.path,
                                    enableSwipe: !(_lockPdfGestures || _selectMode),
                                    swipeHorizontal: false,
                                    autoSpacing: true,
                                    pageFling: true,
                                    onRender: (pages) {
                                      setState(() {
                                        _totalPages = pages ?? 0;
                                        _pdfReady = true;
                                      });
                                    },
                                    onPageChanged: (int? page, int? total) {
                                      setState(() {
                                        _currentPage = page ?? 0;
                                        _totalPages = total ?? _totalPages;
                                        _aiResult = "";
                                        _selectMode = false;
                                        _materials = [];
                                        _selectedMaterialIds.clear();
                                      });
                                    },
                                  ),
                                ),
                              ),
                              if (_overlayVisible)
                                IgnorePointer(
                                  ignoring: true,
                                  child: CustomPaint(
                                    painter: _OverlayPainter(
                                      page: _currentPage,
                                      strokes: _strokes,
                                      activeStroke: _activeStroke,
                                      selectMode: _selectMode,
                                      materials: _materials,
                                      selectedIds: _selectedMaterialIds,
                                    ),
                                  ),
                                ),
                              if (_stories.isNotEmpty)
                                Positioned(
                                  top: 10,
                                  left: 12,
                                  child: _StoryDock(
                                    stories: _stories,
                                    readIds: _readStoryIds,
                                    expanded: _storyDockExpanded,
                                    onToggleExpanded: () =>
                                        setState(() => _storyDockExpanded = !_storyDockExpanded),
                                    onTapStory: (i) => _openStoryViewerAt(i),
                                  ),
                                ),
                              if (!_pdfReady) const Center(child: CircularProgressIndicator()),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: rightWidth,
            child: _panelCollapsed
                ? _CollapsedPanelHandle(
              onOpen: () => setState(() => _panelCollapsed = false),
            )
                : _buildRightPanel(
              onCollapse: () => setState(() => _panelCollapsed = true),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolBar() {
    final currentProfile = _profileFromColor(_currentColor);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.black.withOpacity(0.08))),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: _selectMode ? null : () => setState(() => _tool = ToolMode.pen),
            icon: Icon(Icons.edit, color: _tool == ToolMode.pen ? Colors.blue : null),
            tooltip: "펜",
          ),
          IconButton(
            onPressed: _selectMode ? null : () => setState(() => _tool = ToolMode.highlighter),
            icon: Icon(Icons.brush, color: _tool == ToolMode.highlighter ? Colors.blue : null),
            tooltip: "형광펜",
          ),
          IconButton(
            onPressed: _selectMode ? null : () => setState(() => _tool = ToolMode.eraser),
            icon: Icon(Icons.auto_fix_off, color: _tool == ToolMode.eraser ? Colors.blue : null),
            tooltip: "지우개",
          ),
          const SizedBox(width: 8),
          _colorDot(Colors.yellow),
          _colorDot(const Color(0xFF8E6CEF)),
          _colorDot(const Color(0xFF4FC3F7)),
          _colorDot(const Color(0xFFFF6FAE)),
          _colorDot(const Color(0xFF5EE272)),
          const SizedBox(width: 10),
          Text(
            "${currentProfile.name} (${currentProfile.mode})",
            style: const TextStyle(fontSize: 12, color: Colors.black54),
          ),
          const SizedBox(width: 10),
          const Text("두께", style: TextStyle(fontSize: 12)),
          Expanded(
            child: Slider(
              value: _strokeWidth,
              min: 4,
              max: 22,
              onChanged: _selectMode ? null : (v) => setState(() => _strokeWidth = v),
            ),
          ),
          const SizedBox(width: 8),
          Text("${_currentPage + 1} / ${_totalPages == 0 ? 1 : _totalPages}"),
        ],
      ),
    );
  }

  Widget _colorDot(Color c) {
    return GestureDetector(
      onTap: _selectMode ? null : () => setState(() => _currentColor = c),
      child: Container(
        margin: const EdgeInsets.only(right: 8),
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          border: Border.all(
            color: _currentColor == c ? Colors.black : Colors.black12,
            width: _currentColor == c ? 2 : 1,
          ),
        ),
      ),
    );
  }

  Widget _buildRightPanel({required VoidCallback onCollapse}) {
    final currentProfile = _profileFromColor(_currentColor);
    final pageHighlighterCount =
        _strokes.where((s) => s.page == _currentPage && s.isHighlighter).length;

    return Container(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: Colors.black.withOpacity(0.08))),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    "AI 학습 패널",
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: "패널 접기",
                  onPressed: onCollapse,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              "현재 태그: ${currentProfile.name} (${currentProfile.mode})",
              style: const TextStyle(fontSize: 13, color: Colors.black87),
            ),
            const SizedBox(height: 6),
            Text(
              "현재 페이지: ${_currentPage + 1} / ${_totalPages == 0 ? 1 : _totalPages}, 형광펜 스트로크 $pageHighlighterCount개",
              style: const TextStyle(fontSize: 13, color: Colors.black54),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F7F7),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.black12),
              ),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      "손가락으로도 그리기\n끄면 스타일러스 및 펜만 그립니다",
                      style: TextStyle(fontSize: 12, height: 1.25),
                    ),
                  ),
                  Switch(
                    value: _allowFingerDraw,
                    onChanged: (v) => setState(() => _allowFingerDraw = v),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (!_selectMode) ...[
              _panelButton(
                icon: Icons.auto_awesome,
                text: "스토리 만들기 (현재 페이지)",
                loading: _aiLoading,
                onTap: _aiLoading ? null : _enterSelectMode,
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F7F7),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.black12),
                ),
                child: const Text(
                  "스토리 만들기를 누르면 현재 페이지의 형광펜 구간이 재료 박스로 변환됩니다. 재료를 선택한 다음 만들기를 누르면 OCR로 텍스트를 추출해 스토리를 생성합니다.",
                  style: TextStyle(fontSize: 12, height: 1.35),
                ),
              ),
            ] else ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF7CC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.black12),
                ),
                child: const Text(
                  "현재 페이지에서 스토리에 넣을 재료 박스를 선택하세요",
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _selectAll,
                      child: const Text("전체 선택"),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _clearSelection,
                      child: const Text("전체 해제"),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed:
                      (_aiLoading || _selectedMaterialIds.isEmpty) ? null : _createStoryFromSelection,
                      child: _aiLoading
                          ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                          : Text("만들기 (${_selectedMaterialIds.length}개)"),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _aiLoading ? null : _exitSelectMode,
                      child: const Text("취소"),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text("노트", style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              TextField(
                controller: _noteCtrl,
                maxLines: 4,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: "이 페이지 학습 노트 입력",
                ),
              ),
            ],
            const SizedBox(height: 14),
            const Text("AI 결과", style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F7FF),
                border: Border.all(color: Colors.black12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _aiResult.isEmpty ? "결과가 여기에 표시됩니다" : _aiResult,
                style: const TextStyle(fontSize: 13, height: 1.35),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _panelButton({
    required IconData icon,
    required String text,
    required VoidCallback? onTap,
    bool loading = false,
  }) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: loading ? null : onTap,
        style: ElevatedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 8),
            if (loading)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Text(text),
          ],
        ),
      ),
    );
  }
}

class _CollapsedPanelHandle extends StatelessWidget {
  final VoidCallback onOpen;
  const _CollapsedPanelHandle({required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: Colors.black.withOpacity(0.08))),
        color: const Color(0xFFF8F8FA),
      ),
      child: Center(
        child: IconButton(
          tooltip: "패널 열기",
          onPressed: onOpen,
          icon: const Icon(Icons.chevron_left),
        ),
      ),
    );
  }
}

class _StoryDock extends StatelessWidget {
  final List<StoryItem> stories;
  final Set<String> readIds;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final void Function(int) onTapStory;

  const _StoryDock({
    required this.stories,
    required this.readIds,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onTapStory,
  });

  @override
  Widget build(BuildContext context) {
    final shown = stories.take(6).toList();

    return Material(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: onToggleExpanded,
                icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
              ),
              ...List.generate(shown.length, (i) {
                final s = shown[i];
                final isRead = readIds.contains(s.id);
                return GestureDetector(
                  onTap: () => onTapStory(i),
                  child: Container(
                    margin: const EdgeInsets.only(right: 10),
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(
                        color: isRead ? Colors.black26 : Colors.black87,
                        width: isRead ? 2 : 3,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.08),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        )
                      ],
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      "P${s.page + 1}",
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                );
              }),
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 10),
            Container(
              width: 360,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFB7C3D8),
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.12),
                    blurRadius: 14,
                    offset: const Offset(0, 8),
                  )
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "스토리들은 이렇게 쌓이고 펼치기 가능해",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    "스토리를 누르면 전체 화면으로 열립니다",
                    style: TextStyle(fontSize: 12, color: Colors.black87),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    "${stories.length}개 생성됨",
                    style: const TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class StoryViewer extends StatefulWidget {
  final List<StoryItem> stories;
  final int startIndex;
  final void Function(String id) onMarkRead;

  const StoryViewer({
    super.key,
    required this.stories,
    required this.startIndex,
    required this.onMarkRead,
  });

  @override
  State<StoryViewer> createState() => _StoryViewerState();
}

class _StoryViewerState extends State<StoryViewer> with TickerProviderStateMixin {
  late final PageController _controller;
  late int _index;

  late final AnimationController _progress;
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    _index = widget.startIndex.clamp(0, widget.stories.length - 1);
    _controller = PageController(initialPage: _index);

    _progress = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _next();
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _markRead(_index);
      _progress.forward(from: 0);
    });
  }

  void _markRead(int idx) {
    final id = widget.stories[idx].id;
    widget.onMarkRead(id);
  }

  void _next() {
    if (_index >= widget.stories.length - 1) {
      Navigator.pop(context, "done");
      return;
    }
    _index += 1;
    _markRead(_index);
    _controller.animateToPage(
      _index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    _progress.forward(from: 0);
    setState(() {});
  }

  void _prev() {
    if (_index <= 0) return;
    _index -= 1;
    _markRead(_index);
    _controller.animateToPage(
      _index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    _progress.forward(from: 0);
    setState(() {});
  }

  void _pause(bool v) {
    if (v == _paused) return;
    _paused = v;
    if (_paused) {
      _progress.stop();
    } else {
      _progress.forward();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stories = widget.stories;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: GestureDetector(
          onLongPressStart: (_) => _pause(true),
          onLongPressEnd: (_) => _pause(false),
          onTapUp: (d) {
            final w = MediaQuery.of(context).size.width;
            if (d.globalPosition.dx < w * 0.35) {
              _prev();
            } else {
              _next();
            }
          },
          child: Stack(
            children: [
              PageView.builder(
                controller: _controller,
                itemCount: stories.length,
                onPageChanged: (i) {
                  _index = i;
                  _markRead(i);
                  _progress.forward(from: 0);
                  setState(() {});
                },
                itemBuilder: (context, i) {
                  final s = stories[i];
                  return Center(
                    child: Container(
                      width: math.min(MediaQuery.of(context).size.width - 36, 520),
                      margin: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE9F0FF),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            "P${s.page + 1}  ${s.title}",
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            child: SingleChildScrollView(
                              child: Text(
                                s.text,
                                style: const TextStyle(
                                  fontSize: 13,
                                  height: 1.45,
                                  color: Colors.black,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
              Positioned(
                top: 10,
                left: 10,
                right: 10,
                child: Row(
                  children: List.generate(stories.length, (i) {
                    final filled = i < _index;
                    final isCurrent = i == _index;

                    return Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        height: 3,
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.25),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: filled
                                ? 1
                                : isCurrent
                                ? _progress.value
                                : 0,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(99),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: IconButton(
                  onPressed: () => Navigator.pop(context, "closed"),
                  icon: const Icon(Icons.close, color: Colors.white),
                ),
              ),
              Positioned(
                bottom: 18,
                left: 0,
                right: 0,
                child: Center(
                  child: Opacity(
                    opacity: 0.7,
                    child: Text(
                      _paused ? "일시정지" : "길게 누르면 일시정지",
                      style: const TextStyle(color: Colors.white, fontSize: 12),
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
}

class _OverlayPainter extends CustomPainter {
  final int page;
  final List<Stroke> strokes;
  final Stroke? activeStroke;

  final bool selectMode;
  final List<MaterialBox> materials;
  final Set<String> selectedIds;

  _OverlayPainter({
    required this.page,
    required this.strokes,
    required this.activeStroke,
    required this.selectMode,
    required this.materials,
    required this.selectedIds,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      if (s.page != page) continue;
      _drawStroke(canvas, size, s);
    }

    if (activeStroke != null && activeStroke!.page == page) {
      _drawStroke(canvas, size, activeStroke!);
    }

    if (selectMode) {
      for (final m in materials) {
        if (m.page != page) continue;

        final rect = Rect.fromLTRB(
          m.rect.left * size.width,
          m.rect.top * size.height,
          m.rect.right * size.width,
          m.rect.bottom * size.height,
        );

        final picked = selectedIds.contains(m.id);

        final fill = Paint()
          ..style = PaintingStyle.fill
          ..color = m.color.withOpacity(picked ? 0.22 : 0.10);

        final border = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = picked ? 3 : 2
          ..color = picked ? Colors.black : m.color.withOpacity(0.9);

        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(8)), fill);
        canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(8)), border);

        if (picked) {
          final badgeRect = Rect.fromLTWH(rect.left + 6, rect.top + 6, 22, 22);
          final badgePaint = Paint()..color = Colors.black.withOpacity(0.75);
          canvas.drawRRect(RRect.fromRectAndRadius(badgeRect, const Radius.circular(6)), badgePaint);

          final tp = TextPainter(
            text: const TextSpan(
              text: "✓",
              style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w900),
            ),
            textDirection: TextDirection.ltr,
          )..layout(minWidth: 0, maxWidth: 30);
          tp.paint(canvas, Offset(badgeRect.left + 5.5, badgeRect.top + 2.0));
        }
      }
    }
  }

  void _drawStroke(Canvas canvas, Size size, Stroke s) {
    if (s.points.length < 2) return;

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = s.width
      ..color = s.isHighlighter ? s.color.withOpacity(0.35) : s.color;

    final first = s.points.first.n;
    final path = Path()..moveTo(first.dx * size.width, first.dy * size.height);

    for (int i = 1; i < s.points.length; i++) {
      final n = s.points[i].n;
      path.lineTo(n.dx * size.width, n.dy * size.height);
    }

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter oldDelegate) => true;
}
