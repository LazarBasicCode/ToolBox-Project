import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show ImageFilter;

import 'package:ffmpeg_kit_flutter_new_min_gpl/ffmpeg_kit.dart';
import 'package:flutter/cupertino.dart' show CupertinoSlider;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:liquid_glass_easy/liquid_glass_easy.dart' as lge;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart'
    show
        YoutubeExplode,
        StreamInfo,
        AudioOnlyStreamInfo,
        VideoOnlyStreamInfo,
        MuxedStreamInfo;

// ===========================================================================
// Konstanta & helper
// ===========================================================================

const _muted = Color(0xFF9A9CA5);
const _cardColor = Color(0xE60E0F12);

/// true = api putih/abu (hitam-putih). false = api oranye.
const bool kMonoFlame = true;

const MethodChannel _native = MethodChannel('toolpack/save');

Color _w(double o) => Color.fromRGBO(255, 255, 255, _cl(o, 0, 1));

double _cl(double v, double a, double b) => v < a ? a : (v > b ? b : v);

IconData _kindIcon(String kind) => kind == 'video'
    ? Icons.movie_rounded
    : (kind == 'audio' ? Icons.music_note_rounded : Icons.image_rounded);

String _fmt(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Pegas satu dimensi yang terus berjalan (tanpa restart), jadi gerakannya mulus.
class _Sp {
  _Sp(double v)
      : x = v,
        t = v;
  double x;
  double t;
  double v = 0;
  double k = 380;
  double z = .62;

  bool get settled => (x - t).abs() < .0008 && v.abs() < .02;

  void to(double target, {double k = 380, double z = .62}) {
    t = target;
    this.k = k;
    this.z = z;
  }

  void snap(double value) {
    x = value;
    t = value;
    v = 0;
  }

  void step(double dt) {
    final c = 2 * z * math.sqrt(k);
    var rem = dt;
    while (rem > 1e-9) {
      final h = rem > .008 ? .008 : rem;
      rem -= h;
      v += (-k * (x - t) - c * v) * h;
      x += v * h;
    }
  }
}

/// Menjalankan sekumpulan pegas lewat satu Ticker; berhenti sendiri saat diam.
class _Runner {
  _Runner(TickerProvider vsync, this.springs) {
    _ticker = vsync.createTicker(_onTick);
  }
  final List<_Sp> springs;
  final ValueNotifier<int> tick = ValueNotifier<int>(0);
  late final Ticker _ticker;
  Duration _last = Duration.zero;

  void kick() {
    if (!_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    var dt = (elapsed - _last).inMicroseconds / 1000000.0;
    _last = elapsed;
    if (dt <= 0) dt = 1 / 60;
    if (dt > .034) dt = .034;
    var allSettled = true;
    for (final s in springs) {
      s.step(dt);
      if (!s.settled) allSettled = false;
    }
    if (allSettled) {
      for (final s in springs) {
        s.x = s.t;
        s.v = 0;
      }
      _ticker.stop();
    }
    tick.value++;
  }

  void dispose() {
    _ticker.dispose();
    tick.dispose();
  }
}

// ===========================================================================
// Model & penyimpanan pustaka
// ===========================================================================

class LibItem {
  LibItem({
    required this.name,
    required this.path,
    required this.uri,
    required this.kind,
    required this.folder,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  final String name;
  final String path;
  final String uri;
  final String kind; // video | audio | image
  final String folder;
  final DateTime time;

  String get mime {
    final n = name.toLowerCase();
    if (n.endsWith('.m4a')) return 'audio/mp4';
    if (n.endsWith('.mp3')) return 'audio/mpeg';
    if (n.endsWith('.mp4')) return 'video/mp4';
    return kind == 'video'
        ? 'video/mp4'
        : (kind == 'audio' ? 'audio/mpeg' : 'image/jpeg');
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'uri': uri,
        'kind': kind,
        'folder': folder,
        'time': time.millisecondsSinceEpoch,
      };

  factory LibItem.fromJson(Map<String, dynamic> j) => LibItem(
        name: (j['name'] ?? '').toString(),
        path: (j['path'] ?? '').toString(),
        uri: (j['uri'] ?? '').toString(),
        kind: (j['kind'] ?? 'video').toString(),
        folder: (j['folder'] ?? '').toString(),
        time: DateTime.fromMillisecondsSinceEpoch((j['time'] ?? 0) as int),
      );
}

class _Store {
  static Future<File> _file() async {
    final d = await getApplicationDocumentsDirectory();
    return File('${d.path}/toolpack_library.json');
  }

  static Future<List<LibItem>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      final list = jsonDecode(await f.readAsString()) as List<dynamic>;
      return [
        for (final e in list) LibItem.fromJson(e as Map<String, dynamic>),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<LibItem> items) async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode([for (final i in items) i.toJson()]));
    } catch (_) {}
  }
}

// ===========================================================================
// Edit suara & video (ditulis sendiri; diproses FFmpeg)
// ===========================================================================

class _SoundStyle {
  const _SoundStyle(this.name, this.desc, this.speed, this.pitch, this.fx);
  final String name;
  final String desc;
  final double speed; // kecepatan putar (video ikut menyesuaikan)
  final double pitch; // rasio nada
  final List<String> fx; // filter efek FFmpeg tambahan
}

const _styles = <_SoundStyle>[
  _SoundStyle('Normal', 'Lagu asli', 1.0, 1.0, []),
  _SoundStyle('Sped up', 'Lebih cepat dan tinggi', 1.25, 1.25, []),
  _SoundStyle('Slowed + reverb', 'Lebih lambat dan rendah, dengan gema', .85,
      .85, ['aecho=0.8:0.9:70|140|220:0.4|0.3|0.2']),
  _SoundStyle('Nightcore', 'Jauh lebih cepat dan tinggi', 1.35, 1.35, []),
  _SoundStyle('Lo-fi', 'Hangat, lembut, sedikit lambat', .95, .95,
      ['highpass=f=70', 'lowpass=f=4500', 'aecho=0.7:0.6:30:0.12']),
  _SoundStyle('8D', 'Suara berputar di sekitar kepala. Pakai headphone.', 1.0,
      1.0, ['apulsator=hz=0.15', 'aecho=0.8:0.88:40:0.2']),
  _SoundStyle('Konser', 'Seperti di aula besar', 1.0, 1.0,
      ['aecho=0.8:0.88:90|160|260:0.45|0.35|0.25', 'bass=g=2']),
];

class _Opt {
  const _Opt(this.name, this.desc);
  final String name;
  final String desc;
}

const _looks = <_Opt>[
  _Opt('Normal', 'Warna asli'),
  _Opt('Panas', 'Nuansa hangat, kemerahan'),
  _Opt('Dingin', 'Nuansa sejuk, kebiruan'),
  _Opt('Hitam putih', 'Tanpa warna'),
];

List<String> _atempo(double f) {
  final out = <String>[];
  if ((f - 1).abs() < .0005) return out;
  var r = f;
  while (r < 0.5) {
    out.add('atempo=0.5');
    r /= 0.5;
  }
  while (r > 2.0) {
    out.add('atempo=2.0');
    r /= 2.0;
  }
  out.add('atempo=${r.toStringAsFixed(4)}');
  return out;
}

const _kartuBgs = <_Opt>[
  _Opt('Cover blur', 'Latar dari cover yang dikaburkan'),
  _Opt('Warna cover', 'Gradasi dari warna dominan cover'),
  _Opt('Hitam', 'Polos, fokus ke cover'),
];

const _kartuShapes = <_Opt>[
  _Opt('Kotak', 'Cover persegi, sudut membulat'),
  _Opt('Bulat', 'Cover berbentuk lingkaran'),
];

class EditSpec extends ChangeNotifier {
  int style = 0;
  double tempo = 1.0;
  double semis = 0;
  int look = 0;
  double bass = 0; // dB, -10..+15
  double volume = 1.0; // 0..2 (0%..200%)

  // Kartu (video kartu bergaya pemutar iPhone)
  int kBg = 0;
  int kShape = 0;
  bool kBeat = true;
  bool kTime = true;

  bool get soundChanged =>
      style != 0 ||
      (tempo - 1).abs() > .001 ||
      semis.abs() > .001 ||
      bass.abs() > .05 ||
      (volume - 1).abs() > .005;
  bool get lookChanged => look != 0;
  bool get changed => soundChanged || lookChanged;

  /// Kecepatan total (gaya x tempo). Video dipercepat/diperlambat sama persis.
  double get speed => _styles[style].speed * tempo;
  double get pitch =>
      _styles[style].pitch * math.pow(2, semis / 12).toDouble();

  void update({
    int? style,
    double? tempo,
    double? semis,
    int? look,
    double? bass,
    double? volume,
    int? kBg,
    int? kShape,
    bool? kBeat,
    bool? kTime,
  }) {
    if (style != null) this.style = style;
    if (tempo != null) this.tempo = tempo;
    if (semis != null) this.semis = semis;
    if (look != null) this.look = look;
    if (bass != null) this.bass = bass;
    if (volume != null) this.volume = volume;
    if (kBg != null) this.kBg = kBg;
    if (kShape != null) this.kShape = kShape;
    if (kBeat != null) this.kBeat = kBeat;
    if (kTime != null) this.kTime = kTime;
    notifyListeners();
  }

  void resetTempo() {
    tempo = 1.0;
    semis = 0;
    notifyListeners();
  }

  void resetMix() {
    bass = 0;
    volume = 1.0;
    notifyListeners();
  }

  void resetAll() {
    style = 0;
    tempo = 1.0;
    semis = 0;
    look = 0;
    bass = 0;
    volume = 1.0;
    kBg = 0;
    kShape = 0;
    kBeat = true;
    kTime = true;
    notifyListeners();
  }

  /// Rantai filter audio: nada & kecepatan (asetrate + atempo), efek gaya,
  /// lalu bass dan volume. Limiter dipasang bila suara diperkeras supaya
  /// tidak pecah (clipping).
  String? audioFilter() {
    final st = _styles[style];
    final parts = <String>[];
    final pt = pitch;
    final sp = speed;
    if ((pt - 1).abs() > .0005 || (sp - 1).abs() > .0005) {
      parts.add('aresample=44100');
      if ((pt - 1).abs() > .0005) {
        parts.add('asetrate=${(44100 * pt).round()}');
        parts.add('aresample=44100');
      }
      parts.addAll(_atempo(sp / pt));
    }
    parts.addAll(st.fx);
    if (bass.abs() > .05) parts.add('bass=g=${bass.toStringAsFixed(1)}');
    if ((volume - 1).abs() > .005) {
      parts.add('volume=${volume.toStringAsFixed(2)}');
    }
    if (bass > .05 || volume > 1.005) parts.add('alimiter=limit=0.95:level=0');
    return parts.isEmpty ? null : parts.join(',');
  }

  String? lookFilter() {
    switch (look) {
      case 1:
        return 'colorbalance=rs=0.14:gs=0.03:bs=-0.14:rm=0.10:bm=-0.10,'
            'eq=saturation=1.12';
      case 2:
        return 'colorbalance=rs=-0.12:bs=0.16:rm=-0.08:bm=0.12,'
            'eq=saturation=1.05';
      case 3:
        return 'hue=s=0';
      default:
        return null;
    }
  }
}

// ===========================================================================
// main
// ===========================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassWidgets.initialize();
  runApp(
    LiquidGlassWidgets.wrap(
      child: const ToolboxApp(),
      adaptiveQuality: true,
      brightnessResolver: Theme.maybeBrightnessOf,
    ),
  );
}

class ToolboxApp extends StatelessWidget {
  const ToolboxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Toolbox',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorScheme: const ColorScheme.dark(
          primary: Colors.white,
          onPrimary: Colors.black,
          secondary: Colors.white,
          surface: Color(0xFF0E0F12),
        ),
        textSelectionTheme:
            const TextSelectionThemeData(cursorColor: Colors.white),
        progressIndicatorTheme: ProgressIndicatorThemeData(
          color: Colors.white,
          linearTrackColor: _w(.12),
        ),
      ),
      // Paket glass tidak menyediakan Material ancestor.
      builder: (context, child) =>
          Material(type: MaterialType.transparency, child: child!),
      home: const Shell(),
    );
  }
}

// ===========================================================================
// Latar belakang: wallpaper hitam-putih + gradasi langit di atas sesuai jam
// ===========================================================================

Color _skyColor(DateTime t) {
  final h = t.hour + t.minute / 60.0;
  const keys = <double>[0, 5, 8.5, 13, 16.5, 18.5, 20.5, 24];
  const cols = <Color>[
    Color(0xFF7B3FE4), // malam: ungu
    Color(0xFF6A5CFF), // subuh/pagi: ungu kebiruan
    Color(0xFF3F7DFF), // pagi menuju siang: biru
    Color(0xFF2E9BFF), // siang: biru
    Color(0xFFFF8A3D), // sore: oranye
    Color(0xFFFF6A4D), // senja
    Color(0xFF7B3FE4), // malam: ungu
    Color(0xFF7B3FE4),
  ];
  for (var i = 0; i < keys.length - 1; i++) {
    if (h <= keys[i + 1]) {
      final f = (h - keys[i]) / (keys[i + 1] - keys[i]);
      return Color.lerp(cols[i], cols[i + 1], f)!;
    }
  }
  return cols.last;
}

class TpBackdrop extends StatelessWidget {
  const TpBackdrop({super.key, required this.now});
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = _skyColor(now);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset('assets/wallpaper.jpg', fit: BoxFit.cover, cacheWidth: 720),
        FractionallySizedBox(
          alignment: Alignment.topCenter,
          heightFactor: .30,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [c.withAlpha(170), c.withAlpha(0)],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ===========================================================================
// Shell: GlassScaffold + GlassTabBar.minimizable
// ===========================================================================

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int _tab = 0;
  final List<LibItem> _items = [];
  LibItem? _toast;
  int _toastSeq = 0;
  final _toastBox = GlobalKey();
  Timer? _clock;
  Widget _bg = TpBackdrop(now: DateTime.now());
  final _homeKey = GlobalKey<_HomePageState>();
  late Widget _home;
  late Widget _search;
  late Widget _lib;
  final Widget _me = const MePage();

  // Bar mengecil jadi lingkaran saat scroll turun, membesar saat scroll naik / tap.
  final _minimize = GlassTabBarMinimizeController(
    behavior: GlassBarMinimizeBehavior.onScrollDown,
  );

  @override
  void initState() {
    super.initState();
    _buildPages();
    _clock = Timer.periodic(const Duration(minutes: 10), (_) {
      if (mounted) setState(() => _bg = TpBackdrop(now: DateTime.now()));
    });
    _Store.load().then((l) {
      if (mounted && l.isNotEmpty) {
        setState(() {
          _items.addAll(l);
          _buildPages();
        });
      }
      _scan();
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _minimize.dispose();
    super.dispose();
  }

  // Halaman dibangun sekali dan dipakai ulang, supaya pindah tab ringan.
  void _buildPages() {
    _home = HomePage(
      key: _homeKey,
      items: _items,
      onSaved: _saved,
      onOpen: _open,
    );
    _search = SearchPage(onOpenTool: _openTool);
    _lib = LibraryPage(items: _items, onOpen: _open, onRefresh: _scan);
  }

  void _saved(LibItem it) {
    _items.insert(0, it);
    _Store.save(_items);
    setState(() {
      _toast = it;
      _toastSeq++;
      _buildPages();
    });
  }

  void _open(LibItem it, Rect anchor) => openItemSheet(context, it, anchor);

  /// Membaca isi folder Download/Toolpack (termasuk unduhan versi lama).
  Future<void> _scan() async {
    try {
      final raw = await _native.invokeMethod<List<dynamic>>('scan');
      if (raw == null) return;
      final found = <LibItem>[];
      for (final e in raw) {
        final m = Map<String, dynamic>.from(e as Map);
        final name = (m['name'] ?? '').toString();
        final mime = (m['mime'] ?? '').toString();
        final n = name.toLowerCase();
        var kind = mime.startsWith('video')
            ? 'video'
            : (mime.startsWith('audio')
                ? 'audio'
                : (mime.startsWith('image') ? 'image' : ''));
        if (kind.isEmpty) {
          kind = (n.endsWith('.mp3') || n.endsWith('.m4a') || n.endsWith('.aac'))
              ? 'audio'
              : ((n.endsWith('.jpg') || n.endsWith('.jpeg') || n.endsWith('.png'))
                  ? 'image'
                  : 'video');
        }
        found.add(LibItem(
          name: name,
          path: (m['path'] ?? '').toString(),
          uri: (m['uri'] ?? '').toString(),
          kind: kind,
          folder: (m['folder'] ?? '').toString(),
          time: DateTime.fromMillisecondsSinceEpoch(
              ((m['time'] ?? 0) as num).toInt()),
        ));
      }
      final keys = {for (final f in found) '${f.folder}/${f.name}'};
      final keep = [
        for (final i in _items)
          if (!keys.contains('${i.folder}/${i.name}') &&
              File(i.path).existsSync())
            i,
      ];
      final all = [...found, ...keep];
      all.sort((a, b) => b.time.compareTo(a.time));
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(all);
        _buildPages();
      });
      _Store.save(_items);
    } catch (_) {}
  }

  void _openTool(String id) {
    setState(() => _tab = 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeKey.currentState?.openTool(id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[_home, _search, _lib, _me];
    final top = MediaQuery.paddingOf(context).top;

    return GlassScaffold(
      background: _bg,
      statusBarStyle: GlassStatusBarStyle.light,
      body: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          _minimize.handleNotification(n);
          return false;
        },
        child: Stack(
          children: [
            for (var i = 0; i < pages.length; i++)
              Positioned.fill(
                child: _PageHost(active: i == _tab, child: pages[i]),
              ),
            Positioned(
              top: top + 10,
              left: 14,
              right: 14,
              child: _toast == null
                  ? const SizedBox.shrink()
                  : Container(
                      key: _toastBox,
                      child: TpToast(
                        key: ValueKey(_toastSeq),
                        item: _toast!,
                        onTap: () {
                          final it = _toast!;
                          final ctx = _toastBox.currentContext;
                          final r = ctx != null
                              ? _rectOf(ctx)
                              : Rect.fromLTWH(14, top + 10, 300, 70);
                          setState(() => _toast = null);
                          _open(it, r);
                        },
                        onDone: () {
                          if (mounted) setState(() => _toast = null);
                        },
                      ),
                    ),
            ),
            // Pemutar mini: kecil, melayang di atas navbar, tidak menutupi layar.
            Positioned(
              left: 14,
              right: 14,
              bottom: MediaQuery.paddingOf(context).bottom + 100,
              child: const TpMiniPlayer(),
            ),
          ],
        ),
      ),
      bottomBar: GlassTabBar.minimizable(
        tabs: const [
          GlassTab(icon: Icon(Icons.home_rounded), label: 'Beranda'),
          GlassTab(icon: Icon(Icons.search_rounded), label: 'Cari'),
          GlassTab(icon: Icon(Icons.library_music_rounded), label: 'Pustaka'),
          GlassTab(icon: Icon(Icons.person_rounded), label: 'Kamu'),
        ],
        selectedIndex: _tab,
        onTabSelected: (i) {
          setState(() => _tab = i);
          if (i == 2) _scan();
          _minimize.expand();
        },
        minimizeController: _minimize,
        onMinimizedTabTap: _minimize.expand,
      ),
    );
  }
}

/// Satu halaman tab: fade + geser halus, lalu disembunyikan (tidak digambar)
/// setelah selesai. TickerMode ada DI DALAM animasi, jadi fade tidak macet.
class _PageHost extends StatefulWidget {
  const _PageHost({required this.active, required this.child});
  final bool active;
  final Widget child;

  @override
  State<_PageHost> createState() => _PageHostState();
}

class _PageHostState extends State<_PageHost> {
  late bool _visible = widget.active;

  @override
  void didUpdateWidget(_PageHost old) {
    super.didUpdateWidget(old);
    if (widget.active && !_visible) _visible = true;
  }

  @override
  Widget build(BuildContext context) {
    return Offstage(
      offstage: !_visible,
      child: IgnorePointer(
        ignoring: !widget.active,
        child: AnimatedOpacity(
          opacity: widget.active ? 1 : 0,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          onEnd: () {
            if (!widget.active && _visible && mounted) {
              setState(() => _visible = false);
            }
          },
          child: AnimatedSlide(
            offset: widget.active ? Offset.zero : const Offset(0, .02),
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            child: TickerMode(
              enabled: widget.active,
              child: RepaintBoundary(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

// ===========================================================================
// Widget dasar
// ===========================================================================

EdgeInsets _pagePadding(BuildContext context) => EdgeInsets.fromLTRB(
      18,
      MediaQuery.paddingOf(context).top + 28,
      18,
      170,
    );

InputDecoration _fieldDeco(String hint, {IconData? icon}) => InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: _muted),
      prefixIcon: icon == null ? null : Icon(icon, color: _muted),
      filled: true,
      fillColor: _w(.07),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide(color: _w(.35)),
      ),
    );

String _greeting() {
  final h = DateTime.now().hour;
  if (h < 11) return 'Selamat pagi';
  if (h < 15) return 'Selamat siang';
  if (h < 18) return 'Selamat sore';
  return 'Selamat malam';
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.padding = const EdgeInsets.all(18)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: padding,
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: _w(.06)),
      ),
      child: child,
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
      );
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 16, 0, 8),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            color: _muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
          ),
        ),
      );
}

/// Border liquid glass: putih dan hitam selang-seling di sepanjang tepi.
class _EdgePainter extends CustomPainter {
  _EdgePainter(this.radius, this.strength);
  final double radius;
  final double strength;

  /// Sisi lurus: abu-abu agak terang. Lengkungan: bertransisi ke hitam,
  /// paling gelap tepat di tengah lengkungan (ujung kiri dan kanan).
  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final s = _cl(strength, 0, 1);
    final rect = Offset.zero & size;
    final rr =
        RRect.fromRectAndRadius(rect.deflate(.75), Radius.circular(radius));
    final r = math.min(radius, math.min(size.width, size.height) / 2);
    final f = _cl(r / size.width, 0.02, 0.5);
    final gray = Color.fromRGBO(214, 216, 222, .48 + .25 * s);
    const dark = Color.fromRGBO(0, 0, 0, .92);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [dark, gray, gray, dark],
        stops: [0, f, 1 - f, 1],
      ).createShader(rect);
    canvas.drawRRect(rr, paint);
  }

  @override
  bool shouldRepaint(_EdgePainter old) =>
      old.radius != radius || old.strength != strength;
}

/// Permukaan kaca. backdrop = true menambah blur latar (mahal; hanya untuk
/// permukaan yang benar-benar menutupi konten, mis. notifikasi).
class TpGlass extends StatelessWidget {
  const TpGlass({
    super.key,
    required this.child,
    this.radius = 28,
    this.blur = 18,
    this.strength = 0,
    this.glow = 0,
    this.backdrop = false,
    this.padding = EdgeInsets.zero,
  });
  final Widget child;
  final double radius;
  final double blur;
  final double strength;
  final double glow;
  final bool backdrop;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final st = _cl(strength, 0, 1);
    final gl = _cl(glow, 0, 1);
    Widget body = CustomPaint(
      foregroundPainter: _EdgePainter(radius, st),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_w(.20 + .12 * st), _w(.07 + .07 * st)],
          ),
        ),
        child: child,
      ),
    );
    if (backdrop) {
      body = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: body,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [BoxShadow(color: _w(.15 * gl), blurRadius: 26)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: body,
      ),
    );
  }
}

/// Efek tekan ala iOS: mengecil saat ditekan, membal saat dilepas.
class TpPressable extends StatefulWidget {
  const TpPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = .96,
  });
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  @override
  State<TpPressable> createState() => _TpPressableState();
}

class _TpPressableState extends State<TpPressable> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: Duration(milliseconds: _down ? 120 : 520),
        curve: _down ? Curves.easeOut : Curves.elasticOut,
        child: widget.child,
      ),
    );
  }
}

/// Muncul bertahap: fade + naik pelan.
class TpAppear extends StatelessWidget {
  const TpAppear({super.key, required this.child, this.delay = 0});
  final Widget child;
  final int delay;

  @override
  Widget build(BuildContext context) {
    final total = 700 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: Duration(milliseconds: total),
      curve: Interval(delay / total, 1, curve: Curves.easeOutCubic),
      builder: (context, v, ch) => Opacity(
        opacity: _cl(v, 0, 1),
        child: Transform.translate(offset: Offset(0, 30 * (1 - v)), child: ch),
      ),
      child: child,
    );
  }
}

/// Buka/tutup bagian UI dengan animasi tinggi + fade.
class TpReveal extends StatelessWidget {
  const TpReveal({super.key, required this.show, required this.child});
  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (c, a) => FadeTransition(opacity: a, child: c),
        child: show
            ? KeyedSubtree(key: const ValueKey('show'), child: child)
            : const SizedBox(key: ValueKey('hide'), width: double.infinity),
      ),
    );
  }
}

// ===========================================================================
// Tombol liquid glass: bisa ditahan, mengikuti jari, membal saat dilepas
// ===========================================================================

class TpButton extends StatefulWidget {
  const TpButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool busy;

  @override
  State<TpButton> createState() => _TpButtonState();
}

class _TpButtonState extends State<TpButton> with TickerProviderStateMixin {
  final _p = _Sp(0);
  final _x = _Sp(0);
  final _y = _Sp(0);
  late final _Runner _run = _Runner(this, [_p, _x, _y]);
  bool _held = false;

  bool get _enabled => widget.onTap != null && !widget.busy;

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    if (!_enabled) return;
    _held = true;
    _p.to(1, k: 340, z: .6);
    _run.kick();
    HapticFeedback.selectionClick();
  }

  void _onMove(PointerMoveEvent e) {
    if (!_held) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final d = e.localPosition - Offset(box.size.width / 2, box.size.height / 2);
    _x.to(_cl(d.dx * .09, -10, 10), k: 420, z: .9);
    _y.to(_cl(d.dy * .16, -5, 5), k: 420, z: .9);
    _run.kick();
  }

  void _release() {
    if (!_held) return;
    _held = false;
    _p.to(0, k: 240, z: .48);
    _x.to(0, k: 240, z: .5);
    _y.to(0, k: 240, z: .5);
    _run.kick();
  }

  @override
  Widget build(BuildContext context) {
    final content = Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.busy)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            )
          else if (widget.icon != null)
            Icon(widget.icon, size: 20),
          if (widget.busy || widget.icon != null) const SizedBox(width: 10),
          Text(
            widget.label,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _enabled ? widget.onTap : null,
      // Menyerap geseran vertikal: menahan/menggeser jari di tombol
      // tidak ikut menggulir halaman.
      onVerticalDragUpdate: (_) {},
      child: Listener(
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: ValueListenableBuilder<int>(
          valueListenable: _run.tick,
          builder: (context, _, __) {
            final p = _cl(_p.x, 0, 1.2);
            return Opacity(
              opacity: (_enabled || widget.busy) ? 1 : .45,
              child: Transform.translate(
                offset: Offset(_x.x, _y.x),
                child: Transform.scale(
                  scale: 1 + .06 * _p.x,
                  child: SizedBox(
                    height: 56,
                    child: TpGlass(
                      radius: 28,
                      strength: p,
                      glow: p,
                      child: content,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ===========================================================================
// Pemilih opsi: pil gelap seperti navbar yang meluncur, bisa digeser
// ===========================================================================

class TpChoice extends StatefulWidget {
  const TpChoice({
    super.key,
    required this.labels,
    required this.index,
    required this.onChanged,
  });
  final List<String> labels;
  final int index; // -1 = belum memilih
  final ValueChanged<int> onChanged;

  @override
  State<TpChoice> createState() => _TpChoiceState();
}

class _TpChoiceState extends State<TpChoice> with TickerProviderStateMixin {
  static const double _h = 58;
  static const double _outer = 20;
  static const double _ring = 26;
  static const double _gapIn = 9;
  static const double _minGap = 12;
  static const double _padPill = 9;
  static const double _pillH = 44;

  final _px = _Sp(0);
  final _pw = _Sp(80);
  final _g = _Sp(0);
  final _vis = _Sp(0);
  late final _Runner _run = _Runner(this, [_px, _pw, _g, _vis]);

  double _width = 0;
  double _fs = 15.5;
  List<double> _left = const [];
  List<double> _wid = const [];

  bool _active = false;
  bool _moved = false;
  double _downX = 0;
  double _downY = 0;
  double _lastX = 0;

  double _textW(String s, double fs) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: fs, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    return tp.width;
  }

  void _compute(double width) {
    final n = widget.labels.length;
    var fs = 15.5;
    double content(double f) {
      var sum = 0.0;
      for (final l in widget.labels) {
        sum += _ring + _gapIn + _textW(l, f);
      }
      return sum;
    }

    final avail = width - 2 * _outer;
    var total = content(fs);
    if (total + (n - 1) * _minGap > avail) {
      final fixed = n * (_ring + _gapIn);
      final textSum = total - fixed;
      final room = avail - (n - 1) * _minGap - fixed;
      fs = _cl(fs * room / textSum, 10, 15.5);
      total = content(fs);
    }
    final gap = n > 1 ? _cl((avail - total) / (n - 1), 0, 999) : 0.0;
    final left = <double>[];
    final wid = <double>[];
    var x = _outer;
    for (final l in widget.labels) {
      final w = _ring + _gapIn + _textW(l, fs);
      left.add(x);
      wid.add(w);
      x += w + gap;
    }
    _fs = fs;
    _left = left;
    _wid = wid;
  }

  double _tx(int k) => _left[k] - _padPill;
  double _tw(int k) => _wid[k] + 2 * _padPill;
  double _cx(int k) => _left[k] + _wid[k] / 2;

  int _nearest(double x) {
    var best = 0;
    var bd = double.infinity;
    for (var k = 0; k < _left.length; k++) {
      final d = (x - _cx(k)).abs();
      if (d < bd) {
        bd = d;
        best = k;
      }
    }
    return best;
  }

  void _goTo(int k, {bool animate = true}) {
    if (_left.isEmpty) return;
    if (!animate) {
      _px.snap(_tx(k));
      _pw.snap(_tw(k));
    } else {
      _px.to(_tx(k), k: 360, z: .6);
      _pw.to(_tw(k), k: 360, z: .62);
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(TpChoice old) {
    super.didUpdateWidget(old);
    if (_active || old.index == widget.index || _left.isEmpty) return;
    if (widget.index >= 0) {
      _vis.to(1, k: 300, z: .8);
      _goTo(widget.index);
    } else {
      _vis.to(0, k: 300, z: .9);
    }
    _run.kick();
  }

  void _down(PointerDownEvent e) {
    if (_left.isEmpty) return;
    _active = true;
    _moved = false;
    _downX = e.localPosition.dx;
    _lastX = _downX;
    _downY = e.position.dy;
    final k = _nearest(_downX);
    if (_vis.x < .05) _goTo(k, animate: false);
    _goTo(k);
    _vis.to(1, k: 300, z: .8);
    _g.to(1, k: 320, z: .58);
    _run.kick();
    HapticFeedback.selectionClick();
  }

  void _move(PointerMoveEvent e) {
    if (!_active) return;
    final x = e.localPosition.dx;
    _lastX = x;
    if ((x - _downX).abs() > 6) _moved = true;
    final k = _nearest(x);
    final w = _tw(k);
    final cx = _cl(x, _cx(0), _cx(_left.length - 1));
    _px.to(cx - w / 2, k: 520, z: .9);
    _pw.to(w, k: 380, z: .85);
    _run.kick();
  }

  void _up(PointerUpEvent e) {
    if (!_active) return;
    _active = false;
    final scrolled = (e.position.dy - _downY).abs() > 14 && !_moved;
    if (scrolled) {
      _revert();
      return;
    }
    final k = _nearest(_lastX);
    _goTo(k);
    _g.to(0, k: 260, z: .5);
    _run.kick();
    if (k != widget.index) {
      HapticFeedback.lightImpact();
      widget.onChanged(k);
    }
  }

  void _revert() {
    if (_left.isEmpty) return;
    _active = false;
    _g.to(0, k: 260, z: .5);
    if (widget.index >= 0) {
      _goTo(widget.index);
    } else {
      _vis.to(0, k: 300, z: .9);
    }
    _run.kick();
  }

  Widget _pill(double h) {
    final vis = _cl(_vis.x, 0, 1);
    if (vis < .01) return const SizedBox.shrink();
    final grab = _cl(_g.x, 0, 1);
    final w = _pw.x < 0 ? 0.0 : _pw.x;
    final fill = Color.lerp(
      const Color(0x66000000),
      const Color(0x33FFFFFF),
      grab,
    )!;
    return Align(
      alignment: Alignment.topLeft,
      child: Transform.translate(
        offset: Offset(_px.x, (h - _pillH) / 2),
        child: Opacity(
          opacity: vis,
          child: Transform.scale(
            scale: 1 + .07 * _g.x,
            child: SizedBox(
              width: w,
              height: _pillH,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(_pillH / 2),
                  boxShadow: [BoxShadow(color: _w(.16 * grab), blurRadius: 22)],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(_pillH / 2),
                  child: Builder(
                    builder: (_) => CustomPaint(
                      foregroundPainter: _EdgePainter(_pillH / 2, grab),
                      child: Container(
                        decoration: BoxDecoration(
                          color: fill,
                          borderRadius: BorderRadius.circular(_pillH / 2),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _option(int k) {
    final sel = k == widget.index;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          width: _ring,
          height: _ring,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _w(sel ? .14 : .08),
            border: Border.all(color: _w(sel ? .65 : .32), width: 1.5),
          ),
          alignment: Alignment.center,
          child: AnimatedScale(
            scale: sel ? 1 : 0,
            duration: const Duration(milliseconds: 380),
            curve: Curves.easeOutBack,
            child: Container(
              width: 11,
              height: 11,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
        const SizedBox(width: _gapIn),
        AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 250),
          style: TextStyle(
            fontSize: _fs,
            fontWeight: FontWeight.w700,
            color: sel ? Colors.white : _muted,
          ),
          child: Text(widget.labels[k], maxLines: 1, softWrap: false),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: (_) => _revert(),
      child: Container(
        height: _h,
        decoration: BoxDecoration(
          color: _w(.05),
          borderRadius: BorderRadius.circular(_h / 2),
          border: Border.all(color: _w(.12)),
        ),
        child: LayoutBuilder(
          builder: (context, cons) {
            if (_width != cons.maxWidth ||
                _left.length != widget.labels.length) {
              _width = cons.maxWidth;
              _compute(_width);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted || _active || _left.isEmpty) return;
                if (widget.index >= 0) {
                  _goTo(widget.index, animate: false);
                  _vis.snap(1);
                }
                _run.tick.value++;
              });
            }
            return Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: IgnorePointer(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _run.tick,
                      builder: (context, _, __) => _pill(cons.maxHeight),
                    ),
                  ),
                ),
                for (var k = 0; k < _left.length; k++)
                  Positioned(
                    left: _left[k],
                    top: 0,
                    bottom: 0,
                    child: _option(k),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

// ===========================================================================
// Api beranda (digambar sendiri, ringan)
// ===========================================================================

class TpFlame extends StatefulWidget {
  const TpFlame({super.key, this.size = 48});
  final double size;

  @override
  State<TpFlame> createState() => _TpFlameState();
}

class _TpFlameState extends State<TpFlame>
    with SingleTickerProviderStateMixin {
  final ValueNotifier<double> _t = ValueNotifier<double>(0);
  late final Ticker _tick;
  int _last = 0;

  @override
  void initState() {
    super.initState();
    // ~30 fps sudah cukup untuk api dan jauh lebih hemat GPU daripada 60 fps.
    _tick = createTicker((d) {
      final ms = d.inMilliseconds;
      if (ms - _last >= 33) {
        _last = ms;
        _t.value = (ms % 1800) / 1800.0;
      }
    })
      ..start();
  }

  @override
  void dispose() {
    _tick.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size * 1.15,
      child: RepaintBoundary(
        child: CustomPaint(painter: _FlamePainter(_t)),
      ),
    );
  }
}

class _FlamePainter extends CustomPainter {
  _FlamePainter(this.c) : super(repaint: c);
  final ValueNotifier<double> c;

  static const double _tau = math.pi * 2;

  void _layer(Canvas canvas, Size s, double t, double scale, double phase,
      List<Color> cols) {
    final w = s.width;
    final h = s.height;
    final sway = math.sin(t * _tau + phase) * w * .045;
    final flick = 1 + .06 * math.sin(t * _tau * 3 + phase * 1.7);
    final cx = w / 2;
    final baseY = h * .98;
    final fh = h * .92 * scale * flick;
    final hw = w * .30 * scale;
    final tipX = cx + sway * 2.2;
    final tipY = baseY - fh;

    final path = Path()
      ..moveTo(cx, baseY)
      ..cubicTo(cx - hw * 1.7, baseY - fh * .02, cx - hw * .9 + sway,
          baseY - fh * .62, tipX, tipY)
      ..cubicTo(cx + hw * .9 + sway, baseY - fh * .62, cx + hw * 1.7,
          baseY - fh * .02, cx, baseY)
      ..close();

    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment.topCenter,
        colors: cols,
      ).createShader(Rect.fromLTWH(0, tipY, w, fh));
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = c.value;
    final w = size.width;
    final h = size.height;

    // Cahaya lembut: gradasi radial (tanpa MaskFilter blur yang mahal).
    final center = Offset(w / 2, h * .70);
    final glow = kMonoFlame
        ? const Color.fromRGBO(255, 255, 255, .18)
        : const Color.fromRGBO(255, 120, 20, .24);
    canvas.drawCircle(
      center,
      w * .55,
      Paint()
        ..shader = RadialGradient(colors: [glow, glow.withAlpha(0)])
            .createShader(Rect.fromCircle(center: center, radius: w * .55)),
    );

    if (kMonoFlame) {
      _layer(canvas, size, t, 1.0, 0.0, const [
        Color.fromRGBO(255, 255, 255, .20),
        Color.fromRGBO(255, 255, 255, .55),
      ]);
      _layer(canvas, size, t, .68, 1.3, const [
        Color.fromRGBO(255, 255, 255, .45),
        Color.fromRGBO(255, 255, 255, .85),
      ]);
      _layer(canvas, size, t, .38, 2.6, const [
        Color.fromRGBO(255, 255, 255, .85),
        Color.fromRGBO(255, 255, 255, 1),
      ]);
    } else {
      _layer(canvas, size, t, 1.0, 0.0,
          const [Color(0xFFFF3D00), Color(0xFFFF8A00)]);
      _layer(canvas, size, t, .68, 1.3,
          const [Color(0xFFFF8F00), Color(0xFFFFC107)]);
      _layer(canvas, size, t, .38, 2.6,
          const [Color(0xFFFFD54F), Color(0xFFFFF8E1)]);
    }

    final ember = Paint();
    for (var i = 0; i < 5; i++) {
      final pt = (t + i * .2) % 1;
      final x = w / 2 + math.sin(t * _tau + i * 1.9) * w * .22 * pt;
      final y = h * .72 - pt * h * .78;
      final a = (1 - pt) * .8;
      ember.color = kMonoFlame
          ? Color.fromRGBO(255, 255, 255, a)
          : Color.fromRGBO(255, 190, 70, a);
      canvas.drawCircle(Offset(x, y), (1 - pt) * w * .03 + .6, ember);
    }
  }

  @override
  bool shouldRepaint(_FlamePainter old) => false;
}

// ===========================================================================
// Notifikasi unduhan: kaca, hilang 3 detik, garis RGB penanda waktu, bisa diklik
// ===========================================================================

class TpToast extends StatefulWidget {
  const TpToast({
    super.key,
    required this.item,
    required this.onTap,
    required this.onDone,
  });
  final LibItem item;
  final VoidCallback onTap;
  final VoidCallback onDone;

  @override
  State<TpToast> createState() => _TpToastState();
}

class _TpToastState extends State<TpToast> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  );
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) {
        setState(() => _shown = false);
        Future.delayed(const Duration(milliseconds: 450), () {
          if (mounted) widget.onDone();
        });
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _shown = true);
      _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    return AnimatedSlide(
      offset: _shown ? Offset.zero : const Offset(0, -1.8),
      duration: const Duration(milliseconds: 480),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: _shown ? 1 : 0,
        duration: const Duration(milliseconds: 300),
        child: TpPressable(
          onTap: widget.onTap,
          scale: .97,
          child: TpGlass(
            radius: 30,
            blur: 22,
            backdrop: true,
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
                  child: Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: _w(.14),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(_kindIcon(it.kind)),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Selesai diunduh',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              it.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFD5D7DD),
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right_rounded),
                    ],
                  ),
                ),
                Positioned(
                  left: 22,
                  right: 22,
                  bottom: 9,
                  height: 3,
                  child: AnimatedBuilder(
                    animation: _c,
                    builder: (context, _) => CustomPaint(
                      painter: _RgbLinePainter(_c.value),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RgbLinePainter extends CustomPainter {
  _RgbLinePainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = size.height / 2;
    final w = size.width * (1 - t);
    if (w < r * 2) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = size.height
      ..shader = const LinearGradient(
        colors: [Color(0xFFFF3B3B), Color(0xFF34FF7A), Color(0xFF3B8BFF)],
      ).createShader(rect);
    canvas.drawLine(Offset(r, r), Offset(w - r, r), paint);
  }

  @override
  bool shouldRepaint(_RgbLinePainter old) => old.t != t;
}

// ===========================================================================
// Menu samping (popover) + pemutar mini
//
// Pengganti GlassDialog (pop-up kaca layar penuh yang berat). Menu muncul DI
// SAMPING item yang ditekan / ditahan, ukurannya hanya sebesar isinya, dan
// tampilannya memakai LiquidGlassLite dari paket liquid_glass_easy (tanpa
// shader, tanpa capture layar: hanya satu blur kecil), jadi tetap ringan.
//
// Aturan posisi:
//   Horizontal : utamakan di KANAN item. Kalau kanan tidak muat, di KIRI.
//                Kalau dua-duanya tidak muat (item selebar layar), tepat di
//                bawah / atas item.
//   Vertikal   : utamakan memanjang ke BAWAH (sisi atas menu sejajar atas item).
//                Kalau bawah tidak muat, memanjang ke ATAS. Kalau dua-duanya
//                tidak muat, pilih sisi yang lebih lega.
// ===========================================================================

/// Permukaan kaca untuk menu dan pemutar mini (liquid_glass_easy, mode lite).
class _TpGlassBox extends StatelessWidget {
  const _TpGlassBox({required this.child, this.radius = 26, this.blur = 6});
  final Widget child;
  final double radius;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        boxShadow: const [
          BoxShadow(
            color: Color(0x59000000),
            blurRadius: 30,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: br,
        child: Stack(
          children: [
            Positioned.fill(
              child: lge.LiquidGlassLite(
                shape: lge.LiquidGlassShape(cornerRadius: radius),
                specular: const lge.LiquidGlassLight.specular(thickness: 6),
                glow: const lge.LiquidGlassLight.glow(intensity: .7),
                blur: blur,
                color: const Color(0xB3101114),
                child: const SizedBox.expand(),
              ),
            ),
            child,
          ],
        ),
      ),
    );
  }
}

Rect _rectOf(BuildContext c) {
  final b = c.findRenderObject();
  if (b is! RenderBox || !b.hasSize) return Rect.zero;
  return b.localToGlobal(Offset.zero) & b.size;
}

// ---- isi menu ---------------------------------------------------------------

abstract class TpNode {
  const TpNode();
}

/// Satu baris menu. goto = buka halaman lain di menu yang sama.
class TpItem extends TpNode {
  const TpItem({
    required this.title,
    this.sub,
    this.icon,
    this.checked = false,
    this.onTap,
    this.goto,
    this.close = false,
  });
  final String title;
  final String? sub;
  final IconData? icon;
  final bool checked;
  final VoidCallback? onTap;
  final String? goto;
  final bool close; // tutup menu setelah diketuk
}

class TpHeader extends TpNode {
  const TpHeader(this.title, {this.sub, this.icon});
  final String title;
  final String? sub;
  final IconData? icon;
}

class TpNote extends TpNode {
  const TpNote(this.text);
  final String text;
}

class TpDivider extends TpNode {
  const TpDivider();
}

/// Slider liquid glass di dalam menu. value dinormalkan 0..1.
class TpSlide extends TpNode {
  const TpSlide({
    required this.label,
    required this.valueText,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final String valueText;
  final double value;
  final ValueChanged<double> onChanged;
}

class TpPage {
  const TpPage(this.title, this.nodes);
  final String title;
  final List<TpNode> nodes;
}

typedef TpPages = Map<String, TpPage> Function();

final ValueNotifier<int> _idleTick = ValueNotifier<int>(0);

/// Membuka menu di samping [anchor] (rect item dalam koordinat layar).
Future<void> showTpMenu(
  BuildContext context, {
  required Rect anchor,
  required TpPages pages,
  Listenable? listenable,
  double width = 272,
}) {
  HapticFeedback.selectionClick();
  return Navigator.of(context, rootNavigator: true).push<void>(
    _TpMenuRoute(
      anchor: anchor,
      pages: pages,
      listenable: listenable ?? _idleTick,
      width: width,
    ),
  );
}

class _TpMenuRoute extends PopupRoute<void> {
  _TpMenuRoute({
    required this.anchor,
    required this.pages,
    required this.listenable,
    required this.width,
  });
  final Rect anchor;
  final TpPages pages;
  final Listenable listenable;
  final double width;

  @override
  Color? get barrierColor => const Color(0x1F000000);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Tutup menu';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 150);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _TpMenuHost(
      anchor: anchor,
      pages: pages,
      listenable: listenable,
      width: width,
      animation: animation,
    );
  }
}

/// Ingatan posisi: arah ditentukan sekali (saat pertama tampil), supaya menu
/// tidak melompat ke sisi lain ketika pindah halaman dan ukurannya berubah.
class _Place {
  int side = 99; // 1 kanan, -1 kiri, 0 bawah/atas item
  bool? down; // true = memanjang ke bawah
}

class _MenuPlacer extends SingleChildLayoutDelegate {
  _MenuPlacer(this.anchor, this.safe, this.memo);
  final Rect anchor;
  final EdgeInsets safe;
  final _Place memo;

  static const double _m = 12; // jarak minimum dari tepi layar
  static const double _gap = 10; // jarak menu dari item

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints(
        maxWidth: math.max(0, c.maxWidth - 2 * _m),
        maxHeight: math.max(120, c.maxHeight - safe.top - safe.bottom - 2 * _m),
      );

  @override
  Offset getPositionForChild(Size size, Size child) {
    final w = child.width;
    final h = child.height;
    final top = safe.top + _m;
    final bottom = size.height - safe.bottom - _m;

    if (memo.side == 99) {
      if (anchor.right + _gap + w <= size.width - _m) {
        memo.side = 1;
      } else if (anchor.left - _gap - w >= _m) {
        memo.side = -1;
      } else {
        memo.side = 0;
      }
    }
    final side = memo.side;

    if (memo.down == null) {
      final fromTop = side == 0 ? anchor.bottom + _gap : anchor.top;
      final fromBottom = side == 0 ? anchor.top - _gap : anchor.bottom;
      if (fromTop + h <= bottom) {
        memo.down = true;
      } else if (fromBottom - h >= top) {
        memo.down = false;
      } else {
        memo.down = (bottom - fromTop) >= (fromBottom - top);
      }
    }
    final down = memo.down ?? true;

    final x = side == 1
        ? anchor.right + _gap
        : (side == -1 ? anchor.left - _gap - w : anchor.center.dx - w / 2);
    final y = side == 0
        ? (down ? anchor.bottom + _gap : anchor.top - _gap - h)
        : (down ? anchor.top : anchor.bottom - h);

    return Offset(
      _cl(x, _m, math.max(_m, size.width - _m - w)),
      _cl(y, top, math.max(top, bottom - h)),
    );
  }

  @override
  bool shouldRelayout(_MenuPlacer old) =>
      old.anchor != anchor || old.safe != safe;
}

class _TpMenuHost extends StatefulWidget {
  const _TpMenuHost({
    required this.anchor,
    required this.pages,
    required this.listenable,
    required this.width,
    required this.animation,
  });
  final Rect anchor;
  final TpPages pages;
  final Listenable listenable;
  final double width;
  final Animation<double> animation;

  @override
  State<_TpMenuHost> createState() => _TpMenuHostState();
}

class _TpMenuHostState extends State<_TpMenuHost> {
  final _stack = <String>['root'];
  final _memo = _Place();
  int _dir = 1;

  void _go(String id) => setState(() {
        _dir = 1;
        _stack.add(id);
      });

  void _back() {
    if (_stack.length > 1) {
      setState(() {
        _dir = -1;
        _stack.removeLast();
      });
    }
  }

  void _tap(TpItem it) {
    HapticFeedback.selectionClick();
    if (it.goto != null) {
      _go(it.goto!);
      return;
    }
    it.onTap?.call();
    if (it.close && mounted) Navigator.of(context).pop();
  }

  Widget _node(TpNode n) {
    if (n is TpItem) return _TpRow(item: n, onTap: () => _tap(n));
    if (n is TpHeader) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: Row(
          children: [
            if (n.icon != null)
              Container(
                width: 38,
                height: 38,
                margin: const EdgeInsets.only(right: 12),
                decoration: BoxDecoration(
                  color: _w(.12),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(n.icon, size: 20),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      height: 1.25,
                    ),
                  ),
                  if (n.sub != null)
                    Text(
                      n.sub!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 12),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    if (n is TpNote) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Text(
          n.text,
          style: const TextStyle(color: _muted, fontSize: 12.5, height: 1.3),
        ),
      );
    }
    if (n is TpDivider) {
      return Container(
        height: 1,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        color: _w(.10),
      );
    }
    if (n is TpSlide) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    n.label,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  n.valueText,
                  style: const TextStyle(color: _muted, fontSize: 14),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Center(
              child: lge.LiquidGlassSlider(
                value: _cl(n.value, 0, 1),
                onChanged: n.onChanged,
                width: widget.width - 44,
              ),
            ),
          ],
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _panel(double maxH) {
    final pages = widget.pages();
    final id = _stack.last;
    final page = pages[id] ?? pages['root'] ?? const TpPage('', []);
    final sub = _stack.length > 1;

    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sub) ...[
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _back,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 16, 4),
              child: Row(
                children: [
                  const Icon(Icons.chevron_left_rounded, size: 28),
                  const SizedBox(width: 2),
                  Expanded(
                    child: Text(
                      page.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _node(const TpDivider()),
        ],
        for (final n in page.nodes) _node(n),
      ],
    );

    return RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        child: _TpGlassBox(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(id),
                  tween: Tween<double>(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  builder: (context, v, child) => Opacity(
                    opacity: _cl(v, 0, 1),
                    child: Transform.translate(
                      offset: Offset(14 * _dir * (1 - v), 0),
                      child: child,
                    ),
                  ),
                  child: column,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Alignment _origin() {
    final x = _memo.side == 1 ? -1.0 : (_memo.side == -1 ? 1.0 : 0.0);
    final y = (_memo.down ?? true) ? -1.0 : 1.0;
    return Alignment(x, y);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);
    final maxH = size.height - safe.top - safe.bottom - 24;

    return PopScope(
      canPop: _stack.length == 1,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: CustomSingleChildLayout(
        delegate: _MenuPlacer(widget.anchor, safe, _memo),
        child: AnimatedBuilder(
          animation: widget.animation,
          builder: (context, child) {
            final t = Curves.easeOutCubic.transform(
              _cl(widget.animation.value, 0, 1),
            );
            return Opacity(
              opacity: t,
              child: Transform.scale(
                scale: .9 + .1 * t,
                alignment: _origin(),
                child: child,
              ),
            );
          },
          child: AnimatedBuilder(
            animation: widget.listenable,
            builder: (context, _) => _panel(maxH),
          ),
        ),
      ),
    );
  }
}

class _TpRow extends StatefulWidget {
  const _TpRow({required this.item, required this.onTap});
  final TpItem item;
  final VoidCallback onTap;

  @override
  State<_TpRow> createState() => _TpRowState();
}

class _TpRowState extends State<_TpRow> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapUp: (_) => _set(false),
      onTapCancel: () => _set(false),
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: _down ? _w(.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            if (it.icon != null) ...[
              Icon(it.icon, size: 22),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    it.title,
                    style: const TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (it.sub != null)
                    Text(
                      it.sub!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 12.5),
                    ),
                ],
              ),
            ),
            if (it.checked)
              const Icon(Icons.check_rounded, size: 22)
            else if (it.goto != null)
              const Icon(Icons.chevron_right_rounded, size: 22, color: _muted),
          ],
        ),
      ),
    );
  }
}

/// Ketuk ATAU tahan item: buka menu di sampingnya. Untuk item selebar layar
/// (tidak ada ruang di samping), menu dipasang di samping posisi jari.
class TpItemTap extends StatefulWidget {
  const TpItemTap({super.key, required this.child, required this.onMenu});
  final Widget child;
  final void Function(Rect anchor) onMenu;

  @override
  State<TpItemTap> createState() => _TpItemTapState();
}

class _TpItemTapState extends State<TpItemTap> {
  Offset _pos = Offset.zero;

  Rect _anchor() {
    final r = _rectOf(context);
    final sw = MediaQuery.sizeOf(context).width;
    if (r.width > sw - 300) {
      return Rect.fromLTWH(_pos.dx - 6, r.top, 12, r.height);
    }
    return r;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) => _pos = e.position,
      child: TpPressable(
        onTap: () => widget.onMenu(_anchor()),
        onLongPress: () {
          HapticFeedback.mediumImpact();
          widget.onMenu(_anchor());
        },
        child: widget.child,
      ),
    );
  }
}

// ===========================================================================
// Pemutar mini: tidak menutupi layar, melayang di atas navbar
// ===========================================================================

class _PlayerHub extends ChangeNotifier {
  VideoPlayerController? c;
  String title = '';
  bool video = false;
  bool visible = false;
  bool loading = false;
  String msg = '';
  String err = '';
  double volume = 1;
  int session = 0;
  int _gen = 0;

  bool get ready => c != null && !loading && err.isEmpty;

  Future<void> _drop() async {
    final old = c;
    c = null;
    old?.removeListener(notifyListeners);
    await old?.dispose();
  }

  Future<void> play({
    required String title,
    required bool video,
    required Future<File> Function(void Function(String)) source,
  }) async {
    final gen = ++_gen;
    this.title = title;
    this.video = video;
    visible = true;
    loading = true;
    msg = 'Menyiapkan...';
    err = '';
    session++;
    notifyListeners();
    await _drop();
    try {
      final f = await source((m) {
        if (gen == _gen) {
          msg = m;
          notifyListeners();
        }
      });
      if (gen != _gen) return;
      final ctl = VideoPlayerController.file(f);
      await ctl.initialize();
      if (gen != _gen) {
        await ctl.dispose();
        return;
      }
      await ctl.setVolume(volume);
      ctl.addListener(notifyListeners);
      c = ctl;
      loading = false;
      notifyListeners();
      await ctl.play();
    } catch (e) {
      if (gen != _gen) return;
      loading = false;
      err = '$e';
      notifyListeners();
    }
  }

  Future<void> toggle() async {
    final x = c;
    if (x == null || !ready) return;
    if (x.value.isPlaying) {
      await x.pause();
    } else {
      if (x.value.position >= x.value.duration) {
        await x.seekTo(Duration.zero);
      }
      await x.play();
    }
  }

  void seek(int ms) {
    c?.seekTo(Duration(milliseconds: ms));
  }

  void setVolume(double v) {
    volume = _cl(v, 0, 1);
    c?.setVolume(volume);
    notifyListeners();
  }

  Future<void> close() async {
    _gen++;
    visible = false;
    loading = false;
    err = '';
    notifyListeners();
    await _drop();
  }

  Future<void> fail(String title, String message) async {
    _gen++;
    await _drop();
    this.title = title;
    video = false;
    visible = true;
    loading = false;
    err = message;
    session++;
    notifyListeners();
  }
}

final _PlayerHub _hub = _PlayerHub();

class TpMiniPlayer extends StatelessWidget {
  const TpMiniPlayer({super.key});

  void _more(BuildContext context) {
    showTpMenu(
      context,
      anchor: _rectOf(context),
      listenable: _hub,
      width: 256,
      pages: () => {
        'root': TpPage('', [
          TpSlide(
            label: 'Volume',
            valueText: '${(_hub.volume * 100).round()}%',
            value: _hub.volume,
            onChanged: _hub.setVolume,
          ),
          const TpDivider(),
          TpItem(
            title: 'Tutup pemutar',
            icon: Icons.close_rounded,
            close: true,
            onTap: _hub.close,
          ),
        ]),
      },
    );
  }

  Widget _thumb() {
    final c = _hub.c;
    if (_hub.video && _hub.ready && c != null) {
      var ratio = c.value.aspectRatio;
      if (ratio <= 0) ratio = .56;
      const h = 84.0;
      final w = _cl(h * ratio, 52, 130);
      return GestureDetector(
        onTap: _hub.toggle,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            width: w,
            height: h,
            child: FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: c.value.size.width,
                height: c.value.size.height,
                child: VideoPlayer(c),
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      width: 54,
      height: 54,
      decoration: BoxDecoration(
        color: _w(.10),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Icon(
        _hub.err.isNotEmpty
            ? Icons.error_outline_rounded
            : (_hub.video ? Icons.movie_rounded : Icons.music_note_rounded),
        size: 26,
      ),
    );
  }

  Widget _body() {
    final v = _hub.c?.value;
    final dur = (v?.duration.inMilliseconds ?? 0).toDouble();
    final pos = _cl((v?.position.inMilliseconds ?? 0).toDouble(), 0, dur);

    if (_hub.err.isNotEmpty) {
      return Text(
        _hub.err,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: _muted, fontSize: 12.5),
      );
    }
    if (!_hub.ready) {
      return Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _hub.msg,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _muted, fontSize: 12.5),
            ),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 30,
          child: CupertinoSlider(
            value: pos,
            min: 0,
            max: dur <= 0 ? 1 : dur,
            activeColor: Colors.white,
            onChanged: dur <= 0 ? null : (x) => _hub.seek(x.round()),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _fmt(Duration(milliseconds: pos.round())),
                style: const TextStyle(color: _muted, fontSize: 11.5),
              ),
              Text(
                _fmt(Duration(milliseconds: dur.round())),
                style: const TextStyle(color: _muted, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _hub,
      builder: (context, _) {
        if (!_hub.visible) return const SizedBox.shrink();
        final playing = _hub.c?.value.isPlaying ?? false;
        return TweenAnimationBuilder<double>(
          key: ValueKey(_hub.session),
          tween: Tween<double>(begin: 0, end: 1),
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          builder: (context, t, child) => Opacity(
            opacity: _cl(t, 0, 1),
            child: Transform.translate(
              offset: Offset(0, 26 * (1 - t)),
              child: child,
            ),
          ),
          child: RepaintBoundary(
            child: _TpGlassBox(
              radius: 28,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 6, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _thumb(),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _hub.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          _body(),
                        ],
                      ),
                    ),
                    if (_hub.ready)
                      IconButton(
                        iconSize: 36,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        onPressed: _hub.toggle,
                        icon: Icon(
                          playing
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_fill_rounded,
                        ),
                      ),
                    Builder(
                      builder: (ctx) => IconButton(
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 44,
                        ),
                        onPressed: () => _more(ctx),
                        icon: const Icon(Icons.more_vert_rounded),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ===========================================================================
// Pustaka: menu di samping item (ketuk / tahan)
// ===========================================================================

Future<File> _resolveItemFile(LibItem it) async {
  if (it.path.isNotEmpty && await File(it.path).exists()) return File(it.path);
  if (it.uri.isEmpty) throw Exception('File tidak ditemukan');
  final p = await _native.invokeMethod<String>('cache', {
    'uri': it.uri,
    'name': it.name,
  });
  if (p == null) throw Exception('File tidak bisa dibaca');
  return File(p);
}

Future<void> openItemSheet(BuildContext host, LibItem item, Rect anchor) {
  return showTpMenu(
    host,
    anchor: anchor,
    pages: () => {
      'root': TpPage('', [
        TpHeader(
          item.name,
          sub: 'Download/${item.folder}',
          icon: _kindIcon(item.kind),
        ),
        const TpDivider(),
        TpItem(
          title: 'Putar di Toolbox',
          sub: 'Pemutar mini, tidak menutupi layar',
          icon: Icons.play_circle_outline_rounded,
          close: true,
          onTap: () => _playInApp(item),
        ),
        TpItem(
          title: 'Putar di aplikasi lain',
          sub: 'Pilih aplikasi di HP kamu',
          icon: Icons.open_in_new_rounded,
          close: true,
          onTap: () => _openExternal(item),
        ),
      ]),
    },
  );
}

Future<void> _playInApp(LibItem item) {
  return _hub.play(
    title: item.name,
    video: item.kind == 'video',
    source: (_) => _resolveItemFile(item),
  );
}

Future<void> _openExternal(LibItem item) async {
  try {
    await _native.invokeMethod<bool>('open', {
      'uri': item.uri,
      'mime': item.mime,
    });
  } catch (e) {
    await _hub.fail('Tidak bisa membuka', '$e');
  }
}

// ===========================================================================
// Halaman
// ===========================================================================

// ===========================================================================
// Daftar semua tool + halaman Beranda (5 tool favorit) + halaman Cari
// ===========================================================================

class ToolDef {
  const ToolDef(
    this.id,
    this.name,
    this.desc,
    this.icon,
    this.category, {
    this.soon = false,
    this.keywords = '',
  });
  final String id;
  final String name;
  final String desc;
  final IconData icon;
  final String category;
  final bool soon;
  final String keywords;
}

/// Hanya 5 tool ini yang tampil di Beranda. Sisanya ada di halaman Cari.
const _pinned = <String>['tiktok', 'youtube', 'instagram', 'threads', 'telegram'];

const _tools = <ToolDef>[
  ToolDef('tiktok', 'TikTok', 'Video, musik, cover + musik',
      Icons.music_note_rounded, 'Downloader',
      keywords: 'unduh download video musik kartu'),
  ToolDef('youtube', 'YouTube', 'Video dan audio', Icons.play_arrow_rounded,
      'Downloader',
      keywords: 'unduh download video audio mp3'),
  ToolDef('instagram', 'Instagram', 'Video dan audio dari post / reel',
      Icons.camera_alt_rounded, 'Downloader',
      keywords: 'unduh download reel story'),
  ToolDef('threads', 'Threads', 'Video, audio, dan foto',
      Icons.alternate_email_rounded, 'Downloader',
      keywords: 'unduh download'),
  ToolDef('telegram', 'Telegram', 'Media dari channel publik',
      Icons.send_rounded, 'Downloader',
      keywords: 'unduh download channel'),
  ToolDef('img-edit', 'Edit Gambar', 'Potong, filter, ubah ukuran',
      Icons.image_rounded, 'Gambar',
      soon: true, keywords: 'foto crop resize'),
  ToolDef('img-bg', 'Hapus Latar', 'Pisahkan objek dari latar',
      Icons.auto_fix_high_rounded, 'Gambar',
      soon: true, keywords: 'background remove png'),
  ToolDef('vid-trim', 'Potong Video', 'Potong dan gabungkan klip',
      Icons.content_cut_rounded, 'Video',
      soon: true, keywords: 'trim cut merge'),
  ToolDef('vid-small', 'Kompres Video', 'Perkecil ukuran file',
      Icons.compress_rounded, 'Video',
      soon: true, keywords: 'compress ukuran'),
  ToolDef('vid-gif', 'Video ke GIF', 'Ubah klip menjadi GIF',
      Icons.gif_rounded, 'Video',
      soon: true, keywords: 'gif animasi'),
  ToolDef('aud-conv', 'Konversi Audio', 'mp3, m4a, wav, ogg',
      Icons.swap_horiz_rounded, 'Suara',
      soon: true, keywords: 'convert mp3 wav'),
  ToolDef('aud-cut', 'Potong Audio', 'Ambil bagian lagu favorit',
      Icons.graphic_eq_rounded, 'Suara',
      soon: true, keywords: 'ringtone trim'),
  ToolDef('qr', 'Pembuat QR', 'Buat kode QR dari teks atau link',
      Icons.qr_code_2_rounded, 'Utilitas',
      soon: true, keywords: 'qr code barcode'),
  ToolDef('file-zip', 'Zip & Unzip', 'Kompres dan ekstrak berkas',
      Icons.folder_zip_rounded, 'Utilitas',
      soon: true, keywords: 'zip rar arsip'),
];

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.items,
    required this.onSaved,
    required this.onOpen,
  });
  final List<LibItem> items;
  final void Function(LibItem item) onSaved;
  final void Function(LibItem item, Rect anchor) onOpen;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final Map<String, GlobalKey<_MediaCardState>> _keys = {
    for (final s in _sites) s.id: GlobalKey<_MediaCardState>(),
  };

  List<SiteDef> get _pinnedSites => [
        for (final id in _pinned)
          for (final s in _sites)
            if (s.id == id) s,
      ];

  /// Buka satu kartu downloader (yang lain menutup) lalu gulir ke sana.
  void openTool(String id) {
    for (final e in _keys.entries) {
      if (e.key != id) e.value.currentState?.collapse();
    }
    _keys[id]?.currentState?.expand();
    Future.delayed(const Duration(milliseconds: 200), () {
      final c = _keys[id]?.currentContext;
      if (mounted && c != null) {
        Scrollable.ensureVisible(
          c,
          alignment: .1,
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Widget _tiles() {
    final sites = _pinnedSites;
    final rows = <Widget>[];
    for (var i = 0; i < sites.length; i += 2) {
      final a = sites[i];
      final b = i + 1 < sites.length ? sites[i + 1] : null;
      rows.add(
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
          child: Row(
            children: [
              Expanded(
                child: _ToolTile(
                  icon: a.icon,
                  label: a.name,
                  onTap: () => openTool(a.id),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: b == null
                    ? const SizedBox.shrink()
                    : _ToolTile(
                        icon: b.icon,
                        label: b.name,
                        onTap: () => openTool(b.id),
                      ),
              ),
            ],
          ),
        ),
      );
    }
    return Column(children: rows);
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final count = widget.items
        .where((e) =>
            e.time.year == now.year &&
            e.time.month == now.month &&
            e.time.day == now.day)
        .length;
    final shown = math.min(widget.items.length, 12);
    final sites = _pinnedSites;

    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        TpAppear(child: _Title(_greeting())),
        const TpAppear(
          delay: 50,
          child: Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 0, 10),
            child: Text(
              'Sering dipakai',
              style: TextStyle(fontSize: 15, color: _muted, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        TpAppear(delay: 90, child: _tiles()),
        const SizedBox(height: 14),
        TpAppear(
          delay: 140,
          child: _Card(
            child: Row(
              children: [
                const TpFlame(size: 46),
                const SizedBox(width: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 380),
                      transitionBuilder: (c, a) => FadeTransition(
                        opacity: a,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, .4),
                            end: Offset.zero,
                          ).animate(a),
                          child: c,
                        ),
                      ),
                      child: Text(
                        '$count unduhan hari ini',
                        key: ValueKey(count),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Text('Percikan', style: TextStyle(color: _muted)),
                  ],
                ),
              ],
            ),
          ),
        ),
        const TpAppear(
          delay: 210,
          child: Padding(
            padding: EdgeInsets.fromLTRB(4, 14, 0, 12),
            child: Text(
              'Downloader',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
            ),
          ),
        ),
        for (var i = 0; i < sites.length; i++)
          TpAppear(
            delay: 260 + i * 50,
            child: MediaCard(
              key: _keys[sites[i].id],
              site: sites[i],
              onSaved: widget.onSaved,
            ),
          ),
        TpReveal(
          show: widget.items.isNotEmpty,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 14, 0, 12),
                child: Text(
                  'Lanjutkan',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
              ),
              SizedBox(
                height: 140,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: shown,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (_, i) {
                    final it = widget.items[i];
                    return TpItemTap(
                      onMenu: (r) => widget.onOpen(it, r),
                      child: Container(
                        width: 130,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(color: _w(.08)),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              _w(.16 - (i % 3) * .035),
                              const Color(0xE60E0F12),
                            ],
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Icon(_kindIcon(it.kind), size: 28),
                            Text(
                              it.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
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
      ],
    );
  }
}

class _ToolTile extends StatelessWidget {
  const _ToolTile({
    required this.icon,
    required this.label,
    this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return TpPressable(
      onTap: onTap,
      child: SizedBox(
        height: 64,
        child: CustomPaint(
          foregroundPainter: _EdgePainter(22, 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: Container(
              color: _cardColor,
              child: Row(
                children: [
                  Container(
                    width: 56,
                    color: _w(.08),
                    alignment: Alignment.center,
                    child: Icon(icon, size: 28),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- Cari

class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.onOpenTool});
  final void Function(String id) onOpenTool;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  String _q = '';
  String _cat = 'Semua';

  static final List<String> _cats = [
    'Semua',
    ...{for (final t in _tools) t.category},
  ];

  Widget _chips() {
    return SizedBox(
      height: 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _cats.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final c = _cats[i];
          final sel = c == _cat;
          return TpPressable(
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _cat = c);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: sel ? Colors.white : _w(.08),
                borderRadius: BorderRadius.circular(21),
                border: Border.all(color: sel ? Colors.white : _w(.14)),
              ),
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 260),
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: sel ? Colors.black : Colors.white,
                ),
                child: Text(c),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _grid(List<ToolDef> list) {
    return LayoutBuilder(
      builder: (context, cons) {
        final w = (cons.maxWidth - 10) / 2;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < list.length; i++)
              SizedBox(
                key: ValueKey(list[i].id),
                width: w,
                child: TpAppear(
                  delay: 40 * (i % 6),
                  child: _ToolCard(
                    tool: list[i],
                    onTap: () => widget.onOpenTool(list[i].id),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.toLowerCase().trim();
    final list = _tools
        .where((t) =>
            (_cat == 'Semua' || t.category == _cat) &&
            (q.isEmpty ||
                '${t.name} ${t.desc} ${t.keywords} ${t.category}'
                    .toLowerCase()
                    .contains(q)))
        .toList();
    final grouped = q.isEmpty && _cat == 'Semua';

    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        const TpAppear(child: _Title('Cari')),
        TpAppear(
          delay: 50,
          child: Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 14),
            child: Text(
              '${_tools.length} tool · Beranda hanya menampilkan ${_pinned.length} yang sering dipakai',
              style: const TextStyle(color: _muted, fontSize: 13.5),
            ),
          ),
        ),
        TpAppear(
          delay: 90,
          child: TextField(
            onChanged: (v) => setState(() => _q = v),
            decoration: _fieldDeco('Cari tool, mis. "video" atau "qr"',
                icon: Icons.search_rounded),
          ),
        ),
        const SizedBox(height: 14),
        TpAppear(delay: 130, child: _chips()),
        const SizedBox(height: 18),
        if (list.isEmpty)
          const TpAppear(
            child: _Card(
              child: Row(
                children: [
                  Icon(Icons.search_off_rounded, color: _muted),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text('Tidak ada tool yang cocok.',
                        style: TextStyle(color: _muted)),
                  ),
                ],
              ),
            ),
          )
        else if (grouped)
          for (final cat in _cats.skip(1)) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 0, 10),
              child: Text(
                cat,
                style: const TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w800),
              ),
            ),
            _grid([for (final t in list) if (t.category == cat) t]),
            const SizedBox(height: 18),
          ]
        else
          _grid(list),
      ],
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({required this.tool, required this.onTap});
  final ToolDef tool;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pinned = _pinned.contains(tool.id);
    return Opacity(
      opacity: tool.soon ? .55 : 1,
      child: TpPressable(
        onTap: tool.soon ? null : onTap,
        child: CustomPaint(
          foregroundPainter: _EdgePainter(26, 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: Container(
              color: _cardColor,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: _w(.09),
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Icon(tool.icon, size: 25),
                      ),
                      const Spacer(),
                      if (pinned)
                        const Icon(Icons.push_pin_rounded,
                            size: 16, color: _muted),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    tool.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    tool.desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12.5, color: _muted, height: 1.25),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _w(tool.soon ? .06 : .12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      tool.soon ? 'Segera hadir' : 'Buka',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class LibraryPage extends StatelessWidget {
  const LibraryPage({
    super.key,
    required this.items,
    required this.onOpen,
    required this.onRefresh,
  });
  final List<LibItem> items;
  final void Function(LibItem item, Rect anchor) onOpen;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: [
        TpAppear(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(child: _Title('Pustaka')),
              GlassIconButton(
                icon: const Icon(Icons.refresh_rounded),
                onPressed: () => onRefresh(),
              ),
            ],
          ),
        ),
        const TpAppear(
          delay: 60,
          child: Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'Isi folder Download/Toolpack. Ketuk atau tahan item untuk membuka menu.',
              style: TextStyle(color: _muted),
            ),
          ),
        ),
        if (items.isEmpty)
          const TpAppear(
            delay: 120,
            child: _Card(
              padding: EdgeInsets.zero,
              child: ListTile(title: Text('Belum ada unduhan.')),
            ),
          )
        else
          for (var i = 0; i < items.length; i++)
            TpItemTap(
              onMenu: (r) => onOpen(items[i], r),
              child: _Card(
                padding: EdgeInsets.zero,
                child: ListTile(
                  leading: Icon(_kindIcon(items[i].kind)),
                  title: Text(
                    items[i].name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    'Download/${items[i].folder}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.play_circle_outline_rounded),
                ),
              ),
            ),
      ],
    );
  }
}

class MePage extends StatelessWidget {
  const MePage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      primary: false,
      padding: _pagePadding(context),
      children: const [
        TpAppear(child: _Title('Kamu')),
        TpAppear(
          delay: 70,
          child: _Card(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  title: Text('Toolbox v1.7 (Flutter native)'),
                  subtitle:
                      Text('Tanpa WebView, tanpa HTML. UI digambar Flutter.'),
                ),
                ListTile(
                  title: Text('Geser navbar untuk pindah menu'),
                  subtitle: Text(
                    'Scroll turun: navbar mengecil. Tap untuk membesar.',
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ===========================================================================
// Situs: definisi + pengambil media (extractor)
// ===========================================================================

typedef Fetcher = Future<File> Function(
    String name, void Function(double) onProgress);

class MediaInfo {
  MediaInfo({
    required this.id,
    required this.title,
    required this.author,
    required this.cover,
    this.video,
    this.videoWm,
    this.audio,
    this.audioExt = 'm4a',
    this.image,
    this.track = '',
    this.artist = '',
  });
  final String id;
  final String title;
  final String author;
  final String cover;
  final Fetcher? video; // video (sudah ada suara)
  final Fetcher? videoWm; // video dengan watermark situs (TikTok)
  final Fetcher? audio; // sumber audio terpisah
  final String audioExt; // ekstensi audio bila tanpa edit
  final Fetcher? image; // foto
  final String track; // judul lagu (untuk kartu)
  final String artist; // nama artis (untuk kartu)
}

enum Kind { video, audio, coverAudio, photo }

class SiteDef {
  const SiteDef({
    required this.id,
    required this.name,
    required this.desc,
    required this.icon,
    required this.hint,
    required this.extract,
    this.audioLabel = 'Audio',
    this.tiktok = false,
  });
  final String id;
  final String name;
  final String desc;
  final IconData icon;
  final String hint;
  final String audioLabel;
  final bool tiktok;
  final Future<MediaInfo> Function(String url) extract;

  List<Kind> kinds(MediaInfo m) => [
        if (m.video != null) Kind.video,
        if (m.audio != null || m.video != null) Kind.audio,
        if (m.audio != null && m.cover.isNotEmpty) Kind.coverAudio,
        if (m.image != null && m.video == null) Kind.photo,
      ];

  String label(Kind k) {
    switch (k) {
      case Kind.video:
        return 'Video';
      case Kind.audio:
        return audioLabel;
      case Kind.coverAudio:
        return 'Cover + Musik';
      case Kind.photo:
        return 'Foto';
    }
  }
}

const _sites = <SiteDef>[
  SiteDef(
    id: 'tiktok',
    name: 'TikTok',
    desc: 'Video, musik, cover + musik',
    icon: Icons.music_note_rounded,
    hint: 'Tempel link TikTok di sini',
    audioLabel: 'Musik',
    tiktok: true,
    extract: _extractTikTok,
  ),
  SiteDef(
    id: 'youtube',
    name: 'YouTube',
    desc: 'Video dan audio',
    icon: Icons.play_arrow_rounded,
    hint: 'Tempel link YouTube di sini',
    extract: _extractYoutube,
  ),
  SiteDef(
    id: 'instagram',
    name: 'Instagram',
    desc: 'Video dan audio dari post / reel publik',
    icon: Icons.camera_alt_rounded,
    hint: 'Tempel link post atau reel Instagram',
    extract: _extractInstagram,
  ),
  SiteDef(
    id: 'threads',
    name: 'Threads',
    desc: 'Video, audio, dan foto dari post publik',
    icon: Icons.alternate_email_rounded,
    hint: 'Tempel link post Threads',
    extract: _extractThreads,
  ),
  SiteDef(
    id: 'telegram',
    name: 'Telegram',
    desc: 'Media dari channel publik',
    icon: Icons.send_rounded,
    hint: 'Tempel link t.me/channel/123',
    extract: _extractTelegram,
  ),
];

const _ua = <String, String>{
  'User-Agent':
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/124.0 Mobile Safari/537.36',
  'Accept-Language': 'id,en;q=0.8',
};

const _fbUa = <String, String>{
  'User-Agent':
      'facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)',
  'Accept-Language': 'en',
};

String _unesc(String s) => s
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#064;', '@')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll(r'\/', '/')
    .replaceAll(r'\u0026', '&');

String _safe(String s) {
  final t = s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
  return t.length > 40 ? t.substring(0, 40) : t;
}

Future<String> _getText(String url, {Map<String, String>? headers}) async {
  final r = await http
      .get(Uri.parse(url), headers: headers ?? _ua)
      .timeout(const Duration(seconds: 20));
  if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
  return r.body;
}

/// Unduh URL ke file sementara, dengan laporan progres 0..1.
Future<File> _httpFetch(
  String url,
  String name,
  void Function(double) onProgress, {
  Map<String, String>? headers,
}) async {
  if (url.isEmpty) throw Exception('Link media kosong');
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(url));
    (headers ?? _ua).forEach((k, v) => req.headers[k] = v);
    final res = await client.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    final sink = f.openWrite();
    final total = res.contentLength ?? 0;
    var got = 0;
    await for (final chunk in res.stream) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
    return f;
  } finally {
    client.close();
  }
}

Future<void> _ffmpegRun(List<String> args) async {
  final session = await FFmpegKit.executeWithArguments(args);
  final rc = await session.getReturnCode();
  if (rc == null || rc.getValue() != 0) {
    final out = (await session.getOutput()) ?? '';
    final tail = out.length > 240 ? out.substring(out.length - 240) : out;
    throw Exception('FFmpeg gagal: $tail');
  }
}

Future<Size> _videoSize(File f) async {
  final c = VideoPlayerController.file(f);
  try {
    await c.initialize();
    return c.value.size;
  } finally {
    await c.dispose();
  }
}

/// Watermark teks digambar di Flutter menjadi PNG, lalu ditempel FFmpeg.
Future<File> _wmPng(String text, Size size) async {
  final base = size.shortestSide <= 0 ? 720.0 : size.shortestSide;
  final fs = math.max(24.0, base * .045);
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        color: const Color(0xE6FFFFFF),
        fontSize: fs,
        fontWeight: FontWeight.w800,
        shadows: const [
          Shadow(color: Color(0xB3000000), blurRadius: 4, offset: Offset(2, 2)),
        ],
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  const pad = 8.0;
  final w = (tp.width + pad * 2).ceil();
  final h = (tp.height + pad * 2).ceil();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  tp.paint(canvas, const Offset(pad, pad));
  final img = await rec.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  final dir = await getTemporaryDirectory();
  final f = File('${dir.path}/wm-${DateTime.now().millisecondsSinceEpoch}.png');
  await f.writeAsBytes(data!.buffer.asUint8List());
  return f;
}

// ------------------------------------------------------------------ TikTok

Future<MediaInfo> _extractTikTok(String url) async {
  final r = await http
      .get(Uri.parse(
          'https://www.tikwm.com/api/?hd=1&url=${Uri.encodeComponent(url)}'))
      .timeout(const Duration(seconds: 25));
  final j = jsonDecode(r.body) as Map<String, dynamic>;
  if (j['code'] != 0) {
    throw Exception((j['msg'] ?? 'Link tidak valid').toString());
  }
  final d = j['data'] as Map<String, dynamic>;
  String abs(Object? u) {
    final s = (u ?? '').toString();
    return s.startsWith('/') ? 'https://www.tikwm.com$s' : s;
  }

  final id = (d['id'] ?? DateTime.now().millisecondsSinceEpoch).toString();
  final author = ((d['author'] as Map<String, dynamic>?)?['unique_id'] ?? '')
      .toString();
  final play = abs(d['hdplay'] ?? d['play']);
  final wm = abs(d['wmplay']);
  final music = abs(d['music']);
  final mi = d['music_info'] as Map<String, dynamic>?;
  return MediaInfo(
    id: id,
    title: (d['title'] ?? '').toString(),
    author: author,
    cover: abs(d['cover']),
    video: play.isEmpty ? null : (n, p) => _httpFetch(play, n, p),
    videoWm: wm.isEmpty ? null : (n, p) => _httpFetch(wm, n, p),
    audio: music.isEmpty ? null : (n, p) => _httpFetch(music, n, p),
    audioExt: 'mp3',
    track: (mi?['title'] ?? '').toString(),
    artist: (mi?['author'] ?? '').toString(),
  );
}

// ----------------------------------------------------------------- YouTube

Future<File> _ytDownload(
  StreamInfo info,
  String name,
  void Function(double) onProgress,
) async {
  final yt = YoutubeExplode();
  try {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$name');
    final sink = f.openWrite();
    final total = info.size.totalBytes;
    var got = 0;
    await for (final chunk in yt.videos.streams.get(info)) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) onProgress(got / total);
    }
    await sink.close();
    return f;
  } finally {
    yt.close();
  }
}

Future<MediaInfo> _extractYoutube(String url) async {
  final yt = YoutubeExplode();
  try {
    final v = await yt.videos.get(url);
    final manifest = await yt.videos.streams.getManifest(v.id);

    // Audio terbaik (utamakan m4a/AAC agar tidak perlu dikonversi).
    AudioOnlyStreamInfo? aud;
    for (final a in manifest.audioOnly) {
      if (a.container.name != 'mp4') continue;
      if (aud == null || a.bitrate.bitsPerSecond > aud.bitrate.bitsPerSecond) {
        aud = a;
      }
    }
    if (aud == null) {
      for (final a in manifest.audioOnly) {
        if (aud == null ||
            a.bitrate.bitsPerSecond > aud.bitrate.bitsPerSecond) {
          aud = a;
        }
      }
    }
    // Video-only mp4 resolusi tertinggi (digabung dengan audio via FFmpeg).
    VideoOnlyStreamInfo? vo;
    for (final s in manifest.videoOnly) {
      if (s.container.name != 'mp4') continue;
      if (vo == null || s.videoResolution.height > vo.videoResolution.height) {
        vo = s;
      }
    }
    // Cadangan: stream gabungan (maks. 360p).
    MuxedStreamInfo? mx;
    for (final s in manifest.muxed) {
      if (mx == null || s.videoResolution.height > mx.videoResolution.height) {
        mx = s;
      }
    }
    final audioStream = aud;
    final voStream = vo;
    final mxStream = mx;

    Fetcher? videoF;
    if (voStream != null && audioStream != null) {
      videoF = (name, p) async {
        final tmp = await getTemporaryDirectory();
        final vf = await _ytDownload(voStream, '$name.v', (x) => p(x * .75));
        final af =
            await _ytDownload(audioStream, '$name.a', (x) => p(.75 + x * .2));
        final out = File('${tmp.path}/$name');
        await _ffmpegRun([
          '-y',
          '-i',
          vf.path,
          '-i',
          af.path,
          '-c:v',
          'copy',
          '-c:a',
          audioStream.container.name == 'mp4' ? 'copy' : 'aac',
          '-movflags',
          '+faststart',
          out.path,
        ]);
        return out;
      };
    } else if (mxStream != null) {
      videoF = (name, p) => _ytDownload(mxStream, name, p);
    }

    Fetcher? audioF;
    if (audioStream != null) {
      audioF = (name, p) async {
        final f = await _ytDownload(audioStream, name, p);
        if (audioStream.container.name == 'mp4') return f;
        final out = File('${f.path}.m4a');
        await _ffmpegRun(
            ['-y', '-i', f.path, '-vn', '-c:a', 'aac', '-b:a', '192k', out.path]);
        return out;
      };
    }

    if (videoF == null && audioF == null) {
      throw Exception('Tidak ada stream yang bisa diunduh untuk video ini');
    }
    return MediaInfo(
      id: v.id.value,
      title: v.title,
      author: v.author,
      cover: v.thumbnails.highResUrl,
      video: videoF,
      audio: audioF,
      audioExt: 'm4a',
      track: v.title,
      artist: v.author,
    );
  } finally {
    yt.close();
  }
}

// ------------------------------------------------- Instagram & Threads (OG)

Future<Map<String, String>> _ogTags(String url, {Map<String, String>? ua}) async {
  final html = await _getText(url, headers: ua ?? _fbUa);
  final tags = <String, String>{};
  for (final m in RegExp(
          r'<meta[^>]+(?:property|name)="(og:[^"]+)"[^>]+content="([^"]*)"')
      .allMatches(html)) {
    tags[m.group(1)!] = _unesc(m.group(2)!);
  }
  for (final m in RegExp(
          r'<meta[^>]+content="([^"]*)"[^>]+(?:property|name)="(og:[^"]+)"')
      .allMatches(html)) {
    tags.putIfAbsent(m.group(2)!, () => _unesc(m.group(1)!));
  }
  return tags;
}

MediaInfo _fromUrls({
  required String site,
  required String id,
  required String title,
  required String author,
  String? video,
  String? image,
}) {
  return MediaInfo(
    id: id,
    title: title,
    author: author,
    cover: image ?? '',
    video: video == null ? null : (n, p) => _httpFetch(video, n, p),
    image: (image != null && video == null)
        ? (n, p) => _httpFetch(image, n, p)
        : null,
  );
}

Future<MediaInfo> _extractInstagram(String url) async {
  final m = RegExp(
          r'instagram\.com/(?:[A-Za-z0-9_.]+/)?(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)')
      .firstMatch(url);
  if (m == null) {
    throw Exception('Link Instagram tidak dikenali (post atau reel publik).');
  }
  final code = m.group(1)!;
  var tags = <String, String>{};
  try {
    tags = await _ogTags('https://www.instagram.com/p/$code/');
  } catch (_) {}
  var video = tags['og:video:secure_url'] ?? tags['og:video'];
  var image = tags['og:image'];
  if (video == null && image == null) {
    final html =
        await _getText('https://www.instagram.com/p/$code/embed/captioned/');
    final vm = RegExp(r'"video_url"\s*:\s*"([^"]+)"').firstMatch(html);
    if (vm != null) video = _unesc(vm.group(1)!);
    final im =
        RegExp(r'class="EmbeddedMediaImage"[^>]*src="([^"]+)"').firstMatch(html);
    if (im != null) image = _unesc(im.group(1)!);
  }
  if (video == null && image == null) {
    throw Exception(
        'Media tidak ditemukan. Hanya post/reel publik, dan Instagram sering memblokir permintaan seperti ini.');
  }
  return _fromUrls(
    site: 'instagram',
    id: code,
    title: tags['og:title'] ?? 'Instagram',
    author: '',
    video: video,
    image: image,
  );
}

Future<MediaInfo> _extractThreads(String url) async {
  final m = RegExp(r'threads\.(?:net|com)/@[A-Za-z0-9_.]+/post/([A-Za-z0-9_-]+)')
      .firstMatch(url);
  if (m == null) throw Exception('Link Threads tidak dikenali (post publik).');
  final tags = await _ogTags(url);
  final video = tags['og:video:secure_url'] ?? tags['og:video'];
  final image = tags['og:image'];
  if (video == null && image == null) {
    throw Exception(
        'Media tidak ditemukan. Hanya post publik yang berisi video atau foto.');
  }
  return _fromUrls(
    site: 'threads',
    id: m.group(1)!,
    title: tags['og:title'] ?? 'Threads',
    author: '',
    video: video,
    image: image,
  );
}

// ---------------------------------------------------------------- Telegram

Future<MediaInfo> _extractTelegram(String url) async {
  final m = RegExp(r't\.me/(?:s/)?([A-Za-z0-9_]+)/(\d+)').firstMatch(url);
  if (m == null) {
    throw Exception('Link Telegram tidak dikenali (contoh: t.me/channel/123).');
  }
  final ch = m.group(1)!;
  final no = m.group(2)!;
  final html = await _getText('https://t.me/$ch/$no?embed=1&mode=tme');
  String? first(RegExp re) {
    final g = re.firstMatch(html)?.group(1);
    return g == null ? null : _unesc(g);
  }

  final video = first(RegExp(r'<video[^>]*\ssrc="([^"]+)"'));
  final audio = first(RegExp(r'<audio[^>]*\ssrc="([^"]+)"'));
  final photo = first(RegExp(
      r"tgme_widget_message_photo_wrap[^>]*background-image:url\('([^']+)'\)"));
  final thumb = first(RegExp(
      r"tgme_widget_message_video_thumb[^>]*background-image:url\('([^']+)'\)"));
  final text = first(RegExp(
      r'<div class="tgme_widget_message_text[^>]*>(.*?)</div>',
      dotAll: true));
  if (video == null && audio == null && photo == null) {
    throw Exception(
        'Media tidak ditemukan. Hanya channel publik dengan video, audio, atau foto yang didukung.');
  }
  final title = (text ?? '$ch/$no')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return MediaInfo(
    id: '${ch}_$no',
    title: title.isEmpty ? '$ch/$no' : title,
    author: ch,
    cover: thumb ?? photo ?? '',
    video: video == null ? null : (n, p) => _httpFetch(video, n, p),
    audio: audio == null ? null : (n, p) => _httpFetch(audio, n, p),
    audioExt: 'ogg',
    image: (photo != null && video == null)
        ? (n, p) => _httpFetch(photo, n, p)
        : null,
  );
}

// ===========================================================================
// Kartu (cover + musik): digambar sekali, lalu FFmpeg menganimasikan berdasarkan
// WAKTU VIDEO. Tidak merekam layar, jadi tidak bisa glitch saat layar bergeser.
// ===========================================================================

class KartuAssets {
  KartuAssets(this.card, this.track, this.bar, this.tl, this.tr, this.last);
  final File card; // latar + cover + judul + artis (statis)
  final File track; // jalur progress (abu)
  final File bar; // bar progress (putih)
  final File tl; // daftar angka waktu berjalan (strip)
  final File tr; // daftar sisa waktu (strip)
  final int last; // indeks baris terakhir pada strip
}

Future<File> _savePng(ui.Image img, String name) async {
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  final dir = await getTemporaryDirectory();
  final f = File('${dir.path}/$name');
  await f.writeAsBytes(data!.buffer.asUint8List());
  img.dispose();
  return f;
}

String _mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

TextPainter _tp(
  String text,
  double size, {
  FontWeight w = FontWeight.w500,
  Color c = Colors.white,
  double maxW = double.infinity,
}) {
  final p = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: c, fontSize: size, fontWeight: w),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  );
  p.layout(maxWidth: maxW);
  return p;
}

Future<double> _mediaDuration(File f) async {
  final c = VideoPlayerController.file(f);
  try {
    await c.initialize();
    return c.value.duration.inMilliseconds / 1000.0;
  } finally {
    await c.dispose();
  }
}

/// Warna rata-rata gambar (dikecilkan ke 8x8 lalu dirata-rata).
Future<Color> _avgColor(ui.Image img) async {
  const n = 8;
  final rec = ui.PictureRecorder();
  Canvas(rec).drawImageRect(
    img,
    Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
    const Rect.fromLTWH(0, 0, 8, 8),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final small = await rec.endRecording().toImage(n, n);
  final bd = await small.toByteData(format: ui.ImageByteFormat.rawRgba);
  small.dispose();
  if (bd == null) return const Color(0xFF2A2C33);
  var r = 0, g = 0, b = 0;
  for (var i = 0; i < n * n; i++) {
    r += bd.getUint8(i * 4);
    g += bd.getUint8(i * 4 + 1);
    b += bd.getUint8(i * 4 + 2);
  }
  return Color.fromARGB(255, r ~/ (n * n), g ~/ (n * n), b ~/ (n * n));
}

/// bg: 0 cover blur, 1 gradasi warna cover, 2 hitam polos.
/// shape: 0 kotak membulat, 1 lingkaran.
Future<KartuAssets> _renderKartu({
  required String track,
  required String artist,
  File? cover,
  required double dur,
  int bg = 0,
  int shape = 0,
}) async {
  const full = Rect.fromLTWH(0, 0, 720, 1280);
  ui.Image? art;
  if (cover != null) {
    try {
      art = await decodeImageFromList(await cover.readAsBytes());
    } catch (_) {}
  }
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(full, Paint()..color = const Color(0xFF101114));
  if (bg == 2) {
    c.drawRect(full, Paint()..color = const Color(0xFF000000));
  } else if (bg == 1 && art != null) {
    final avg = await _avgColor(art);
    c.drawRect(
      full,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          const Offset(0, 1280),
          [
            Color.lerp(avg, const Color(0xFF000000), .22)!,
            Color.lerp(avg, const Color(0xFF000000), .80)!,
          ],
        ),
    );
  } else {
    if (art != null) {
      c.saveLayer(
        full,
        Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 45, sigmaY: 45),
      );
      paintImage(
          canvas: c, rect: full.inflate(120), image: art, fit: BoxFit.cover);
      c.restore();
    }
    c.drawRect(full, Paint()..color = const Color(0x73000000));
  }
  final coverRect = RRect.fromRectAndRadius(
    const Rect.fromLTWH(100, 190, 520, 520),
    Radius.circular(shape == 1 ? 260 : 40),
  );
  c.drawRRect(
    coverRect.shift(const Offset(0, 18)),
    Paint()
      ..color = const Color(0x59000000)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26),
  );
  if (art != null) {
    c.save();
    c.clipRRect(coverRect);
    paintImage(
        canvas: c, rect: coverRect.outerRect, image: art, fit: BoxFit.cover);
    c.restore();
  } else {
    c.drawRRect(coverRect, Paint()..color = const Color(0xFF2A2C33));
  }
  _tp(track.isEmpty ? '—' : track, 46, w: FontWeight.w800, maxW: 592)
      .paint(c, const Offset(64, 770));
  _tp(artist, 32, c: const Color(0xB3FFFFFF), maxW: 592)
      .paint(c, const Offset(64, 832));
  final card = await _savePng(
      await rec.endRecording().toImage(720, 1280), 'kartu-card.png');
  art?.dispose();

  Future<File> pill(Color col, String name) async {
    final r = ui.PictureRecorder();
    Canvas(r).drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 592, 8),
        const Radius.circular(4),
      ),
      Paint()..color = col,
    );
    return _savePng(await r.endRecording().toImage(592, 8), name);
  }

  final trk = await pill(const Color(0x40FFFFFF), 'kartu-track.png');
  final bar = await pill(const Color(0xF2FFFFFF), 'kartu-bar.png');

  // Strip angka waktu: baris ke-k = detik ke-k. FFmpeg memotong barisnya sesuai t.
  final n = math.min(dur.ceil() + 1, 1200);
  const rows = 100;
  const lw = 140.0;
  const lh = 40.0;
  final cols = (n / rows).ceil();
  final sh = math.min(n, rows) * lh;

  Future<File> strip(String Function(int) text, bool right, String name) async {
    final r = ui.PictureRecorder();
    final cc = Canvas(r);
    for (var k = 0; k < n; k++) {
      final p = _tp(text(k), 26,
          c: const Color(0xCCFFFFFF), w: FontWeight.w600, maxW: lw);
      final dx = (k ~/ rows) * lw;
      final dy = (k % rows) * lh;
      final x = right ? dx + lw - p.width : dx;
      p.paint(cc, Offset(x, dy + (lh - p.height) / 2));
    }
    return _savePng(
        await r.endRecording().toImage((cols * lw).round(), sh.round()), name);
  }

  final tl = await strip((k) => _mmss(k), false, 'kartu-tl.png');
  final tr = await strip(
      (k) => '-${_mmss(math.max(0, (dur - k).round()))}', true, 'kartu-tr.png');
  return KartuAssets(card, trk, bar, tl, tr, n - 1);
}

// ===========================================================================
// Kartu downloader generik (satu kartu per situs) + menu edit
// ===========================================================================

/// Judul opsi + tombol ⋮. Menu muncul di samping tombol (kanan; kalau tidak
/// muat, di kiri), memanjang ke bawah; kalau bawah tidak muat, ke atas.
class _OptionHeader extends StatelessWidget {
  const _OptionHeader({required this.text, required this.onMenu});
  final String text;
  final void Function(Rect anchor) onMenu;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 0, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              style: const TextStyle(
                color: _muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.1,
              ),
            ),
          ),
          Builder(
            builder: (ctx) => TpPressable(
              scale: .9,
              onTap: () => onMenu(_rectOf(ctx)),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _w(.08),
                  border: Border.all(color: _w(.14)),
                ),
                child: const Icon(Icons.more_vert_rounded, size: 22),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class MediaCard extends StatefulWidget {
  const MediaCard({super.key, required this.site, required this.onSaved});
  final SiteDef site;
  final void Function(LibItem item) onSaved;

  @override
  State<MediaCard> createState() => _MediaCardState();
}

class _MediaCardState extends State<MediaCard> {
  final _url = TextEditingController();
  final _wmText = TextEditingController();
  final EditSpec _edit = EditSpec();
  final Map<String, File> _cache = {};

  bool _open = false;
  bool _checking = false;
  bool _downloading = false;
  double? _progress;
  String _status = '';
  MediaInfo? _info;
  List<Kind> _kinds = const [];
  int _kindIdx = -1;
  int _wmIdx = -1;

  SiteDef get _site => widget.site;
  bool get _busy => _checking || _downloading;

  Kind? get _kind =>
      (_kindIdx >= 0 && _kindIdx < _kinds.length) ? _kinds[_kindIdx] : null;

  List<String> get _wmLabels => _site.tiktok
      ? const ['Tanpa', 'TikTok', 'Custom']
      : const ['Tanpa', 'Custom'];

  /// 0 = tanpa, 1 = watermark situs (TikTok), 2 = teks custom, -1 = belum dipilih.
  int get _wmKind =>
      _wmIdx < 0 ? -1 : (_site.tiktok ? _wmIdx : (_wmIdx == 1 ? 2 : 0));

  bool get _canDownload {
    final k = _kind;
    if (_info == null || k == null) return false;
    if (k != Kind.video) return true;
    final w = _wmKind;
    if (w == 0 || w == 1) return true;
    return w == 2 && _wmText.text.trim().isNotEmpty;
  }

  @override
  void initState() {
    super.initState();
    _edit.addListener(_onEdit);
  }

  void _onEdit() {
    if (mounted) setState(() {});
  }

  void expand() {
    if (!_open) setState(() => _open = true);
  }

  void collapse() {
    if (_open) setState(() => _open = false);
  }

  @override
  void dispose() {
    _edit.removeListener(_onEdit);
    _edit.dispose();
    _url.dispose();
    _wmText.dispose();
    super.dispose();
  }

  String _id() => _safe(_info?.id ?? 'x');

  String _folder(Kind k) {
    switch (k) {
      case Kind.video:
        return 'Toolpack/${_site.name}/Video';
      case Kind.audio:
        return 'Toolpack/${_site.name}/${_site.audioLabel}';
      case Kind.coverAudio:
        return 'Toolpack/${_site.name}/Cover-Musik';
      case Kind.photo:
        return 'Toolpack/${_site.name}/Foto';
    }
  }

  // ------------------------------------------------------------------ cek

  Future<void> _check() async {
    final u = _url.text.trim();
    if (u.isEmpty) {
      setState(() => _status = 'Masukkan link dulu.');
      return;
    }
    _edit.resetAll();
    _cache.clear();
    setState(() {
      _checking = true;
      _progress = null;
      _status = 'Mengambil data...';
      _info = null;
      _kinds = const [];
      _kindIdx = -1;
      _wmIdx = -1;
    });
    try {
      final info = await _site.extract(u).timeout(const Duration(seconds: 45));
      final kinds = _site.kinds(info);
      if (kinds.isEmpty) throw Exception('Tidak ada media yang bisa diunduh');
      if (!mounted) return;
      setState(() {
        _info = info;
        _kinds = kinds;
        _status = '';
      });
    } catch (e) {
      if (mounted) setState(() => _status = 'Gagal: $e');
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        // Keyboard ditutup SETELAH hasil tampil, supaya halaman tidak melompat.
        FocusManager.instance.primaryFocus?.unfocus();
      }
    }
  }

  // ------------------------------------------------------------ sumber file

  Future<File> _srcFile(String key, Fetcher f, String name) async {
    final k = '${_id()}-$key';
    final hit = _cache[k];
    if (hit != null && await hit.exists()) return hit;
    final file = await f(name, (p) {
      if (mounted && _downloading && (p - (_progress ?? 0)).abs() >= .01) {
        setState(() => _progress = p);
      }
    });
    _cache[k] = file;
    return file;
  }

  // ----------------------------------------------------------- proses edit

  /// Membuat file hasil edit. preview = true: hanya 12 detik pertama, kecil.
  Future<void> _produce(
    String out, {
    required bool preview,
    void Function(String)? status,
  }) async {
    final info = _info!;
    final id = _id();
    final kind = _kind ?? Kind.video;
    final e = _edit;
    final af = e.audioFilter();
    final look = e.lookFilter();
    final speed = e.speed <= 0 ? 1.0 : e.speed;
    final lim = preview ? <String>['-t', '12'] : <String>[];
    void st(String m) => status?.call(m);

    // Audio saja
    if (kind == Kind.audio) {
      st('Menyiapkan audio...');
      final src = info.audio != null
          ? await _srcFile(
              'a', info.audio!, '${_site.id}-$id-a.${info.audioExt}')
          : await _srcFile('v', info.video!, '${_site.id}-$id-v.mp4');
      st('Memproses suara (FFmpeg)...');
      await _ffmpegRun([
        '-y',
        '-i',
        src.path,
        '-vn',
        if (af != null) ...['-af', af],
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        ...lim,
        out,
      ]);
      return;
    }

    // Kartu: cover + musik
    if (kind == Kind.coverAudio) {
      st('Menyiapkan cover & musik...');
      File? cover;
      try {
        cover = await _srcFile(
          'c',
          (n, p) => _httpFetch(info.cover, n, p),
          '${_site.id}-$id-cover.jpg',
        );
      } catch (_) {}
      final music = await _srcFile(
          'a', info.audio!, '${_site.id}-$id-a.${info.audioExt}');
      final dur = (await _mediaDuration(music)) / speed;
      st('Menggambar kartu...');
      final k = await _renderKartu(
        track: info.track.isNotEmpty ? info.track : info.title,
        artist: info.artist.isNotEmpty ? info.artist : info.author,
        cover: cover,
        dur: dur,
        bg: e.kBg,
        shape: e.kShape,
      );
      st('Membuat video kartu (FFmpeg)... biarkan aplikasi terbuka');
      final d = dur.toStringAsFixed(3);
      final last = k.last;
      // Urutan input: kartu, jalur, bar, [angka waktu kiri, kanan], musik.
      final ins = <File>[k.card, k.track, k.bar];
      var tlI = -1;
      var trI = -1;
      if (e.kTime) {
        tlI = ins.length;
        ins.add(k.tl);
        trI = ins.length;
        ins.add(k.tr);
      }
      final musicI = ins.length;
      String crop(int inp, String outName) =>
          "[$inp:v]format=rgba,crop=140:40:"
          "x='140*floor(min(floor(t),$last)/100)':"
          "y='40*mod(min(floor(t),$last),100)'[$outName]";
      final afc = af ?? 'anull';
      final lookTail = look == null ? '' : ',$look';
      final fcs = <String>[
        '[1:v]format=rgba[trk]',
        '[2:v]format=rgba[bar]',
        "[trk][bar]overlay=x='-w+w*min(t/$d,1)':y=0[prog]",
        if (e.kTime) crop(tlI, 'tl'),
        if (e.kTime) crop(trI, 'tr'),
        e.kBeat
            ? '[$musicI:a]$afc,asplit=2[aout][avis]'
            : '[$musicI:a]$afc[aout]',
        if (e.kBeat)
          '[avis]showfreqs=s=592x90:mode=bar:fscale=log:ascale=sqrt:'
              'win_size=2048:averaging=8:colors=white:rate=30,'
              'format=rgba,colorkey=black:0.3:0.1[beat]',
        '[0:v][prog]overlay=64:1030[v1]',
      ];
      var cur = 'v1';
      if (e.kTime) {
        fcs.add('[$cur][tl]overlay=64:1056[v2]');
        fcs.add('[v2][tr]overlay=516:1056[v3]');
        cur = 'v3';
      }
      fcs.add(e.kBeat
          ? '[$cur][beat]overlay=64:896,format=yuv420p$lookTail[vout]'
          : '[$cur]format=yuv420p$lookTail[vout]');
      final fc = fcs.join(';');
      Iterable<String> img(File f) =>
          ['-loop', '1', '-framerate', '30', '-i', f.path];
      await _ffmpegRun([
        '-y',
        for (final f in ins) ...img(f),
        '-i',
        music.path,
        '-filter_complex',
        fc,
        '-map',
        '[vout]',
        '-map',
        '[aout]',
        '-c:v',
        'libx264',
        '-preset',
        'ultrafast',
        '-crf',
        preview ? '28' : '24',
        '-pix_fmt',
        'yuv420p',
        '-r',
        '30',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        '-t',
        (preview ? 12.0 : dur + .3).toStringAsFixed(3),
        '-movflags',
        '+faststart',
        out,
      ]);
      return;
    }

    // Video
    final siteWm = _wmKind == 1 && info.videoWm != null;
    st('Menyiapkan video...');
    final video = await _srcFile(
      siteWm ? 'wv' : 'v',
      siteWm ? info.videoWm! : info.video!,
      '${_site.id}-$id-${siteWm ? 'wm' : 'v'}.mp4',
    );
    final post = <String>[
      if ((speed - 1).abs() > .0005) 'setpts=PTS/${speed.toStringAsFixed(4)}',
      if (preview) 'scale=-2:480',
    ];
    final customWm = _wmKind == 2 && _wmText.text.trim().isNotEmpty;
    final needsVideo = look != null || customWm || post.isNotEmpty;
    final vArgs = needsVideo
        ? [
            '-c:v',
            'libx264',
            '-preset',
            'ultrafast',
            '-crf',
            preview ? '30' : '24',
            '-pix_fmt',
            'yuv420p',
          ]
        : ['-c:v', 'copy'];
    final aArgs = af != null
        ? ['-af', af, '-c:a', 'aac', '-b:a', '192k']
        : ['-c:a', 'copy'];

    if (customWm) {
      st('Membuat watermark...');
      final size = await _videoSize(video);
      final png = await _wmPng(_wmText.text.trim(), size);
      final pre = look ?? 'null';
      final fc = '[0:v]$pre[a];[a][1:v]overlay=W-w-28:H-h-40[b];'
          '[b]${post.isEmpty ? 'null' : post.join(',')}[v]';
      st('Memproses (FFmpeg)...');
      await _ffmpegRun([
        '-y',
        '-i',
        video.path,
        '-i',
        png.path,
        '-filter_complex',
        fc,
        '-map',
        '[v]',
        '-map',
        '0:a?',
        ...vArgs,
        ...aArgs,
        ...lim,
        out,
      ]);
    } else {
      final vf = <String>[if (look != null) look, ...post];
      st('Memproses (FFmpeg)...');
      await _ffmpegRun([
        '-y',
        '-i',
        video.path,
        if (vf.isNotEmpty) ...['-vf', vf.join(',')],
        ...vArgs,
        ...aArgs,
        ...lim,
        out,
      ]);
    }
  }

  Future<File> _renderPreview(void Function(String) status) async {
    final tmp = await getTemporaryDirectory();
    final ext = _kind == Kind.audio ? 'm4a' : 'mp4';
    final out =
        '${tmp.path}/preview-${DateTime.now().millisecondsSinceEpoch}.$ext';
    await _produce(out, preview: true, status: status);
    return File(out);
  }

  Future<LibItem> _save(
    File f,
    String sub,
    String name,
    String mime,
    String kind,
  ) async {
    final r = await _native.invokeMapMethod<String, String>('save', {
      'path': f.path,
      'sub': sub,
      'name': name,
      'mime': mime,
    });
    return LibItem(
      name: name,
      path: r?['path'] ?? '',
      uri: r?['uri'] ?? '',
      kind: kind,
      folder: sub,
    );
  }

  Future<void> _download() async {
    final info = _info;
    final kind = _kind;
    if (info == null || kind == null || !_canDownload) return;
    final id = _id();
    final sid = _site.id;
    setState(() {
      _downloading = true;
      _progress = 0;
      _status = 'Mengunduh...';
    });
    try {
      final tmp = await getTemporaryDirectory();
      final customWm = kind == Kind.video && _wmKind == 2;
      final edited = kind == Kind.coverAudio ||
          (kind != Kind.photo && _edit.soundChanged) ||
          ((kind == Kind.video) && _edit.lookChanged) ||
          customWm;
      final derivedAudio = kind == Kind.audio && info.audio == null;
      final LibItem item;

      void onStatus(String m) {
        if (mounted) {
          setState(() {
            _progress = null;
            _status = m;
          });
        }
      }

      if (kind == Kind.photo) {
        final name = '$sid-$id.jpg';
        final f = await _srcFile('i', info.image!, name);
        item = await _save(f, _folder(kind), name, 'image/jpeg', 'image');
      } else if (kind == Kind.video && !edited) {
        final siteWm = _wmKind == 1 && info.videoWm != null;
        final name = siteWm ? '$sid-wm-$id.mp4' : '$sid-$id.mp4';
        final f = await _srcFile(
            siteWm ? 'wv' : 'v', siteWm ? info.videoWm! : info.video!, name);
        item = await _save(f, _folder(kind), name, 'video/mp4', 'video');
      } else if (kind == Kind.audio && !edited && !derivedAudio) {
        final ext = info.audioExt;
        final name = '$sid-$id.$ext';
        final f = await _srcFile('a', info.audio!, name);
        item = await _save(f, _folder(kind), name,
            ext == 'mp3' ? 'audio/mpeg' : 'audio/mp4', 'audio');
      } else {
        final name = kind == Kind.audio
            ? '$sid-$id-edit.m4a'
            : (kind == Kind.coverAudio
                ? '$sid-$id-kartu.mp4'
                : '$sid-$id-edit.mp4');
        final out = '${tmp.path}/$name';
        await _produce(out, preview: false, status: onStatus);
        item = await _save(
          File(out),
          _folder(kind),
          name,
          kind == Kind.audio ? 'audio/mp4' : 'video/mp4',
          kind == Kind.audio ? 'audio' : 'video',
        );
      }
      widget.onSaved(item);
      if (mounted) setState(() => _status = 'Selesai ✓ Download/${item.folder}');
    } catch (e) {
      if (mounted) setState(() => _status = 'Gagal: $e');
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _progress = null;
        });
      }
    }
  }

  // ------------------------------------------------------------- menu samping

  String _tempoText() {
    final t = _edit.tempo.toStringAsFixed(1).replaceAll('.', ',');
    if (_edit.semis.abs() < .01) return '$t×';
    final n = _edit.semis.round();
    return '$t× · ${n > 0 ? '+' : ''}$n';
  }

  String _dbText(double v) => '${v > 0 ? '+' : ''}${v.round()} dB';

  String _pctText(double v) => '${(v * 100).round()}%';

  String _soundSummary() {
    final e = _edit;
    if (!e.soundChanged) return 'Normal';
    final p = <String>[
      if (e.style != 0) _styles[e.style].name,
      if ((e.tempo - 1).abs() > .001 || e.semis.abs() > .001) _tempoText(),
      if (e.bass.abs() > .05) 'Bass ${_dbText(e.bass)}',
      if ((e.volume - 1).abs() > .005) 'Vol ${_pctText(e.volume)}',
    ];
    return p.join(' · ');
  }

  String _kartuSummary() =>
      '${_kartuBgs[_edit.kBg].name} · ${_kartuShapes[_edit.kShape].name}';

  void _showPreview() {
    if (_info == null) return;
    _hub.play(
      title: 'Pratinjau',
      video: _kind != Kind.audio,
      source: _renderPreview,
    );
  }

  void _openMenu(Rect anchor, {required bool showVideo, required bool card}) {
    showTpMenu(
      context,
      anchor: anchor,
      listenable: _edit,
      pages: () => _menuPages(showVideo: showVideo, card: card),
    );
  }

  /// Semua halaman menu ⋮. Dibangun ulang setiap EditSpec berubah, jadi
  /// centang, angka slider, dan ringkasan selalu terbaru.
  Map<String, TpPage> _menuPages({required bool showVideo, required bool card}) {
    final e = _edit;
    return {
      'root': TpPage('', [
        TpItem(
          title: 'Pratinjau',
          sub: 'Dengar hasil edit',
          icon: Icons.play_circle_outline_rounded,
          close: true,
          onTap: _showPreview,
        ),
        const TpDivider(),
        if (card)
          TpItem(
            title: 'Kartu',
            sub: _kartuSummary(),
            icon: Icons.phone_iphone_rounded,
            goto: 'kartu',
          ),
        if (showVideo)
          TpItem(
            title: 'Video',
            sub: _looks[e.look].name,
            icon: Icons.movie_outlined,
            goto: 'video',
          ),
        TpItem(
          title: 'Suara',
          sub: _soundSummary(),
          icon: Icons.graphic_eq_rounded,
          goto: 'sound',
        ),
      ]),
      'video': TpPage('Video', [
        for (var i = 0; i < _looks.length; i++)
          TpItem(
            title: _looks[i].name,
            sub: _looks[i].desc,
            checked: e.look == i,
            close: true,
            onTap: () => e.update(look: i),
          ),
      ]),
      'sound': TpPage('Suara', [
        TpItem(
          title: 'Gaya suara',
          sub: _styles[e.style].name,
          icon: Icons.auto_awesome_rounded,
          goto: 'style',
        ),
        TpItem(
          title: 'Tempo dan nada',
          sub: _tempoText(),
          icon: Icons.speed_rounded,
          goto: 'tempo',
        ),
        TpItem(
          title: 'Bass dan volume',
          sub: '${_dbText(e.bass)} · ${_pctText(e.volume)}',
          icon: Icons.equalizer_rounded,
          goto: 'mix',
        ),
      ]),
      'style': TpPage('Gaya suara', [
        for (var i = 0; i < _styles.length; i++)
          TpItem(
            title: _styles[i].name,
            sub: _styles[i].desc,
            checked: e.style == i,
            close: true,
            onTap: () => e.update(style: i),
          ),
      ]),
      'tempo': TpPage('Tempo dan nada', [
        TpSlide(
          label: 'Tempo',
          valueText: '${e.tempo.toStringAsFixed(2)}×',
          value: (e.tempo - .5) / 1.5,
          onChanged: (n) => e.update(
            tempo: _cl(((.5 + 1.5 * n) / .05).round() * .05, .5, 2.0),
          ),
        ),
        TpSlide(
          label: 'Nada',
          valueText: '${e.semis.round()} semiton',
          value: (e.semis + 12) / 24,
          onChanged: (n) => e.update(semis: (n * 24 - 12).roundToDouble()),
        ),
        const TpDivider(),
        TpItem(
          title: 'Atur ulang',
          icon: Icons.restart_alt_rounded,
          onTap: e.resetTempo,
        ),
      ]),
      'mix': TpPage('Bass dan volume', [
        TpSlide(
          label: 'Bass',
          valueText: _dbText(e.bass),
          value: (e.bass + 10) / 25,
          onChanged: (n) => e.update(bass: (n * 25 - 10).roundToDouble()),
        ),
        TpSlide(
          label: 'Volume',
          valueText: _pctText(e.volume),
          value: e.volume / 2,
          onChanged: (n) => e.update(
            volume: _cl(((n * 2) / .05).round() * .05, 0, 2.0),
          ),
        ),
        const TpNote('Ikut ke pratinjau dan hasil unduhan.'),
        const TpDivider(),
        TpItem(
          title: 'Atur ulang',
          icon: Icons.restart_alt_rounded,
          onTap: e.resetMix,
        ),
      ]),
      'kartu': TpPage('Kartu', [
        TpItem(
          title: 'Latar',
          sub: _kartuBgs[e.kBg].name,
          icon: Icons.blur_on_rounded,
          goto: 'k_bg',
        ),
        TpItem(
          title: 'Bentuk cover',
          sub: _kartuShapes[e.kShape].name,
          icon: Icons.album_rounded,
          goto: 'k_shape',
        ),
        TpItem(
          title: 'Visual beat',
          sub: e.kBeat ? 'Tampil' : 'Disembunyikan',
          icon: Icons.equalizer_rounded,
          checked: e.kBeat,
          onTap: () => e.update(kBeat: !e.kBeat),
        ),
        TpItem(
          title: 'Angka waktu',
          sub: e.kTime ? 'Tampil' : 'Disembunyikan',
          icon: Icons.timer_outlined,
          checked: e.kTime,
          onTap: () => e.update(kTime: !e.kTime),
        ),
      ]),
      'k_bg': TpPage('Latar kartu', [
        for (var i = 0; i < _kartuBgs.length; i++)
          TpItem(
            title: _kartuBgs[i].name,
            sub: _kartuBgs[i].desc,
            checked: e.kBg == i,
            close: true,
            onTap: () => e.update(kBg: i),
          ),
      ]),
      'k_shape': TpPage('Bentuk cover', [
        for (var i = 0; i < _kartuShapes.length; i++)
          TpItem(
            title: _kartuShapes[i].name,
            sub: _kartuShapes[i].desc,
            checked: e.kShape == i,
            close: true,
            onTap: () => e.update(kShape: i),
          ),
      ]),
    };
  }

  Widget _editSummary({required bool showVideo, required bool card}) {
    final e = _edit;
    final parts = <String>[
      if (e.style != 0) _styles[e.style].name,
      if ((e.tempo - 1).abs() > .001) '${e.tempo.toStringAsFixed(2)}×',
      if (e.semis.abs() > .001) '${e.semis.round()} semiton',
      if (e.bass.abs() > .05) 'Bass ${_dbText(e.bass)}',
      if ((e.volume - 1).abs() > .005) 'Volume ${_pctText(e.volume)}',
      if (showVideo && e.look != 0) _looks[e.look].name,
      if (card && e.kBg != 0) 'Latar ${_kartuBgs[e.kBg].name.toLowerCase()}',
      if (card && e.kShape != 0) 'Cover ${_kartuShapes[e.kShape].name.toLowerCase()}',
      if (card && !e.kBeat) 'Tanpa beat',
      if (card && !e.kTime) 'Tanpa angka waktu',
    ];
    return TpReveal(
      show: parts.isNotEmpty,
      child: Padding(
        padding: const EdgeInsets.only(left: 6, bottom: 8),
        child: Text(
          'Edit: ${parts.join(' · ')}',
          style: const TextStyle(color: Color(0xFFC9CBD2), fontSize: 13),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ UI

  Widget _header() {
    return TpPressable(
      onTap: () => setState(() => _open = !_open),
      scale: .98,
      child: Row(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: _w(.08),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _w(.10)),
            ),
            child: Icon(_site.icon, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_site.name} Downloader',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w700),
                ),
                Text(
                  _site.desc,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _muted),
                ),
              ],
            ),
          ),
          AnimatedRotation(
            turns: _open ? .5 : 0,
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutCubic,
            child: const Icon(Icons.keyboard_arrow_down_rounded, size: 30),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final info = _info;
    final kind = _kind;
    final title = (info?.title ?? '').isEmpty ? '(tanpa judul)' : info!.title;
    final by = (info?.author ?? '').isEmpty ? '' : ' — @${info!.author}';

    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _url,
            readOnly: _busy,
            keyboardType: TextInputType.url,
            decoration: _fieldDeco(_site.hint),
          ),
          const SizedBox(height: 14),
          TpButton(
            label: 'Cek Link',
            busy: _checking,
            onTap: _busy ? null : _check,
          ),
          TpReveal(
            show: _busy && _progress != null,
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(value: _progress, minHeight: 4),
              ),
            ),
          ),
          TpReveal(
            show: _status.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.only(top: 12, left: 4),
              child: Text(_status, style: const TextStyle(color: _muted)),
            ),
          ),
          TpReveal(
            show: info != null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: SizedBox(
                        width: 86,
                        height: 115,
                        child: (info == null || info.cover.isEmpty)
                            ? Container(
                                color: _w(.08),
                                child: Icon(_site.icon, size: 28),
                              )
                            : Image.network(
                                info.cover,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    Container(color: _w(.08)),
                              ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        '$title$by',
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFC9CBD2),
                          fontSize: 15,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                TpChoice(
                  labels: [for (final k in _kinds) _site.label(k)],
                  index: _kindIdx,
                  onChanged: (i) => setState(() {
                    _kindIdx = i;
                    if (_kinds[i] != Kind.video) _wmIdx = -1;
                  }),
                ),
                // Video: opsi watermark + menu ⋮ (Pratinjau, Video, Suara)
                TpReveal(
                  show: kind == Kind.video,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _OptionHeader(
                        text: 'Opsi video · watermark',
                        onMenu: (r) =>
                            _openMenu(r, showVideo: true, card: false),
                      ),
                      _editSummary(showVideo: true, card: false),
                      TpChoice(
                        labels: _wmLabels,
                        index: _wmIdx,
                        onChanged: (i) => setState(() => _wmIdx = i),
                      ),
                      TpReveal(
                        show: _wmKind == 2,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: TextField(
                            controller: _wmText,
                            onChanged: (_) => setState(() {}),
                            decoration: _fieldDeco('Teks watermark custom'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Audio: hanya menu Suara
                TpReveal(
                  show: kind == Kind.audio,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _OptionHeader(
                        text: 'Opsi ${_site.audioLabel.toLowerCase()}',
                        onMenu: (r) =>
                            _openMenu(r, showVideo: false, card: false),
                      ),
                      _editSummary(showVideo: false, card: false),
                    ],
                  ),
                ),
                // Kartu: menu Video (warna kartu) dan Suara
                TpReveal(
                  show: kind == Kind.coverAudio,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _OptionHeader(
                        text: 'Opsi kartu',
                        onMenu: (r) =>
                            _openMenu(r, showVideo: true, card: true),
                      ),
                      _editSummary(showVideo: true, card: true),
                      const Padding(
                        padding: EdgeInsets.only(left: 6),
                        child: Text(
                          'Dibuat sebagai video kartu: cover, judul, bar waktu '
                          'dan beat. Dirender per-frame, tidak merekam layar.',
                          style: TextStyle(color: _muted, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
                TpReveal(
                  show: _canDownload,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: TpButton(
                      label: 'Download',
                      icon: Icons.download_rounded,
                      busy: _downloading,
                      onTap: _busy ? null : _download,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _Card(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 480),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(),
            if (_open) _body(),
          ],
        ),
      ),
    );
  }
}
